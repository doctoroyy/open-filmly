import 'dart:io';

import 'package:path/path.dart' as p;

import '../../data/models/media.dart';

/// Read-only naming proposal for a library item.
///
/// Diagnostic only: never renames files. A blocked proposal means metadata
/// identity is too weak to trust as a filename source.
class MediaNamingProposal {
  const MediaNamingProposal({
    required this.mediaId,
    required this.title,
    required this.currentName,
    required this.proposedName,
    required this.ruleId,
    required this.confidence,
    required this.evidence,
    required this.blocked,
    this.blockReason = '',
    this.collisionRisk = false,
    this.sidecars = const [],
  });

  final String mediaId;
  final String title;
  final String currentName;
  final String proposedName;
  final String ruleId;
  final double confidence;
  final String evidence;
  final bool blocked;
  final String blockReason;
  final bool collisionRisk;
  final List<String> sidecars;

  bool get needsRename =>
      !blocked &&
      currentName.isNotEmpty &&
      proposedName.isNotEmpty &&
      currentName != proposedName;

  Map<String, dynamic> toJson() => {
    'id': mediaId,
    'title': title,
    'currentName': currentName,
    'proposedName': proposedName,
    'ruleId': ruleId,
    'confidence': confidence,
    'evidence': evidence,
    'blocked': blocked,
    if (blockReason.isNotEmpty) 'blockReason': blockReason,
    'collisionRisk': collisionRisk,
    if (sidecars.isNotEmpty) 'sidecars': sidecars,
    'status': blocked
        ? 'blocked'
        : needsRename
        ? 'needsRename'
        : 'ok',
  };
}

/// Produces review-only filename proposals for movies and episodes.
///
/// Rules:
/// - movies with year → `Title (Year).ext`
/// - TV with SxxEyy → `Show - SxxEyy.ext`
/// - release/quality tokens are preserved as evidence, never as the proposed stem
/// - missing or ambiguous identity blocks the proposal instead of guessing
class MediaNamingService {
  const MediaNamingService();

  static final RegExp _episodeToken = RegExp(
    r'(?:^|[^a-z0-9])s(\d{1,2})[\s._-]*e(\d{1,3})(?:[^a-z0-9]|$)',
    caseSensitive: false,
  );
  static final RegExp _chineseEpisodeToken = RegExp(
    r'第?\s*(\d{1,2})\s*季.*?第?\s*(\d{1,3})\s*集',
  );
  static final RegExp _releaseNoise = RegExp(
    r'\b(?:1080p|2160p|720p|480p|4k|uhd|hdr10\+|hdr10|hdr|dv|web-?dl|webrip|'
    r'bluray|blu-?ray|remux|x264|x265|h\.?264|h\.?265|hevc|aac|dts|atmos|'
    r'proper|repack|extended|theatrical)\b|[._\-](?:chn|chs|cht|eng|jpn)',
    caseSensitive: false,
  );

  /// Stable observation token for a proposal against the current filesystem.
  ///
  /// Includes media id, source path, current/proposed names, size and mtime when
  /// the source is a reachable local file. Confirm/execute recompute this and
  /// reject the row when it no longer matches the plan snapshot.
  String fingerprint(Media item, MediaNamingProposal proposal) {
    final source = _sourcePath(item);
    var size = -1;
    var mtime = -1;
    if (source.isNotEmpty &&
        !source.contains('://') &&
        !source.startsWith('smb:')) {
      try {
        final file = File(source);
        if (file.existsSync()) {
          final stat = file.statSync();
          size = stat.size;
          mtime = stat.modified.millisecondsSinceEpoch;
        }
      } catch (_) {
        // Network or permission failures leave size/mtime unset so a later
        // re-observation still compares the path and proposed names.
      }
    }
    return [
      item.id,
      source,
      proposal.currentName,
      proposal.proposedName,
      '$size',
      '$mtime',
    ].join('\u001f');
  }

  MediaNamingProposal propose(Media item) {
    final source = _sourcePath(item);
    final currentName = source.isEmpty ? '' : p.basename(source);
    final extension = currentName.isEmpty
        ? ''
        : p.extension(currentName).toLowerCase();
    final sidecars = _relatedSidecarLabels(source);

    final episode = _episodeIdentity(item);
    if (item.type == MediaType.tv || episode != null) {
      return _proposeEpisode(
        item: item,
        currentName: currentName,
        extension: extension,
        episode: episode,
        sidecars: sidecars,
      );
    }

    return _proposeMovie(
      item: item,
      currentName: currentName,
      extension: extension,
      sidecars: sidecars,
    );
  }

  List<MediaNamingProposal> scan(Iterable<Media> items, {int limit = 48}) {
    final proposals = <MediaNamingProposal>[];
    final proposedCounts = <String, int>{};

    for (final item in items) {
      final proposal = propose(item);
      if (!proposal.needsRename && !proposal.blocked) continue;
      proposals.add(proposal);
      if (proposal.proposedName.isNotEmpty) {
        proposedCounts[proposal.proposedName] =
            (proposedCounts[proposal.proposedName] ?? 0) + 1;
      }
    }

    final flagged = proposals.map((item) {
      final collisions = proposedCounts[item.proposedName] ?? 0;
      if (collisions <= 1 || item.blocked) return item;
      return MediaNamingProposal(
        mediaId: item.mediaId,
        title: item.title,
        currentName: item.currentName,
        proposedName: item.proposedName,
        ruleId: item.ruleId,
        confidence: item.confidence,
        evidence: '${item.evidence} · 批量内目标名冲突',
        blocked: item.blocked,
        blockReason: item.blockReason,
        collisionRisk: true,
        sidecars: item.sidecars,
      );
    }).toList(growable: false);

    flagged.sort((a, b) {
      int rank(MediaNamingProposal item) {
        if (item.blocked) return 2;
        if (item.collisionRisk) return 1;
        return 0;
      }

      final byRank = rank(a).compareTo(rank(b));
      if (byRank != 0) return byRank;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });

    return flagged.take(limit).toList(growable: false);
  }

  MediaNamingProposal _proposeMovie({
    required Media item,
    required String currentName,
    required String extension,
    required List<String> sidecars,
  }) {
    final title = item.title.trim();
    final year = item.year.trim();
    final hasIdentity = item.tmdbId != null || year.isNotEmpty;

    if (title.isEmpty) {
      return MediaNamingProposal(
        mediaId: item.id,
        title: item.title,
        currentName: currentName,
        proposedName: '',
        ruleId: 'movie.title_year',
        confidence: 0,
        evidence: '缺少可用标题',
        blocked: true,
        blockReason: 'missingTitle',
        sidecars: sidecars,
      );
    }

    if (!hasIdentity) {
      return MediaNamingProposal(
        mediaId: item.id,
        title: item.title,
        currentName: currentName,
        proposedName: '',
        ruleId: 'movie.title_year',
        confidence: 0.2,
        evidence: '未匹配元数据身份，拒绝用猜测标题改名',
        blocked: true,
        blockReason: 'missingIdentity',
        sidecars: sidecars,
      );
    }

    final safeTitle = _sanitizeStem(title);
    final proposedStem = year.isEmpty ? safeTitle : '$safeTitle ($year)';
    final proposedName = extension.isEmpty
        ? proposedStem
        : '$proposedStem$extension';
    final releaseBits = _releaseTokens(p.basenameWithoutExtension(currentName));

    return MediaNamingProposal(
      mediaId: item.id,
      title: item.title,
      currentName: currentName,
      proposedName: proposedName,
      ruleId: 'movie.title_year',
      confidence: item.tmdbId != null ? (year.isNotEmpty ? 0.92 : 0.78) : 0.62,
      evidence: [
        '规则 Title (Year)',
        if (item.tmdbId != null) '已匹配 TMDB',
        if (year.isNotEmpty) '年份 $year',
        if (releaseBits.isNotEmpty) '保留证据: $releaseBits',
        if (sidecars.isNotEmpty) '关联旁车 ${sidecars.length}',
      ].join(' · '),
      blocked: false,
      sidecars: sidecars,
    );
  }

  MediaNamingProposal _proposeEpisode({
    required Media item,
    required String currentName,
    required String extension,
    required ({int season, int episode, String label})? episode,
    required List<String> sidecars,
  }) {
    if (item.title.trim().isEmpty || episode == null) {
      return MediaNamingProposal(
        mediaId: item.id,
        title: item.title,
        currentName: currentName,
        proposedName: '',
        ruleId: 'tv.show_sxxexx',
        confidence: 0.15,
        evidence: '缺少剧集 SxxEyy 身份，拒绝猜测集号',
        blocked: true,
        blockReason: 'missingEpisodeIdentity',
        sidecars: sidecars,
      );
    }

    if (item.tmdbId == null && item.year.trim().isEmpty) {
      return MediaNamingProposal(
        mediaId: item.id,
        title: item.title,
        currentName: currentName,
        proposedName: '',
        ruleId: 'tv.show_sxxexx',
        confidence: 0.25,
        evidence: '未匹配剧集元数据，拒绝把不确定标题写入文件名',
        blocked: true,
        blockReason: 'missingIdentity',
        sidecars: sidecars,
      );
    }

    final show = _sanitizeStem(_showStem(item.title.trim()));
    final proposedStem = '$show - ${episode.label}';
    final proposedName = extension.isEmpty
        ? proposedStem
        : '$proposedStem$extension';
    final releaseBits = _releaseTokens(p.basenameWithoutExtension(currentName));

    return MediaNamingProposal(
      mediaId: item.id,
      title: item.title,
      currentName: currentName,
      proposedName: proposedName,
      ruleId: 'tv.show_sxxexx',
      confidence: item.tmdbId != null ? 0.9 : 0.65,
      evidence: [
        '规则 Show - SxxEyy',
        episode.label,
        if (item.tmdbId != null) '已匹配 TMDB',
        if (releaseBits.isNotEmpty) '保留证据: $releaseBits',
        if (sidecars.isNotEmpty) '关联旁车 ${sidecars.length}',
      ].join(' · '),
      blocked: false,
      sidecars: sidecars,
    );
  }

  String _sourcePath(Media item) {
    final full = item.fullPath?.trim() ?? '';
    if (full.isNotEmpty) return full;
    return item.path.trim();
  }

  ({int season, int episode, String label})? _episodeIdentity(Media item) {
    final value = '${item.title} ${item.path} ${item.fullPath ?? ''}';
    final match =
        _episodeToken.firstMatch(value) ??
        _chineseEpisodeToken.firstMatch(value);
    if (match == null) return null;
    final season = int.tryParse(match.group(1) ?? '');
    final episode = int.tryParse(match.group(2) ?? '');
    if (season == null || episode == null) return null;
    final label =
        'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}';
    return (season: season, episode: episode, label: label);
  }

  String _showStem(String title) {
    return title
        .replaceAll(
          RegExp(
            r'[\s._\-]*(?:s\d{1,2}e\d{1,3}|第?\s*\d+\s*季.*?第?\s*\d+\s*集)\s*$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
  }

  String _sanitizeStem(String value) {
    var stem = value
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (stem.isEmpty) stem = 'Untitled';
    if (RegExp(
      r'^(con|prn|aux|nul|com\d|lpt\d)$',
      caseSensitive: false,
    ).hasMatch(stem)) {
      stem = '_$stem';
    }
    return stem;
  }

  String _releaseTokens(String stem) {
    return _releaseNoise
        .allMatches(stem)
        .map(
          (match) =>
              match.group(0)?.replaceAll(RegExp(r'^[._\-]+'), '') ?? '',
        )
        .where((token) => token.isNotEmpty)
        .toSet()
        .take(4)
        .join(' ');
  }

  /// Labels related sidecar types next to the video; no filesystem writes.
  List<String> _relatedSidecarLabels(String sourcePath) {
    if (sourcePath.isEmpty) return const [];
    if (sourcePath.contains('://') || sourcePath.startsWith('smb:')) {
      return const [];
    }
    try {
      final directory = Directory(p.dirname(sourcePath));
      if (!directory.existsSync()) return const [];
      final stem = p.basenameWithoutExtension(sourcePath).toLowerCase();
      final labels = <String>{};
      for (final entity in directory.listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        final lower = name.toLowerCase();
        if (!lower.startsWith(stem)) continue;
        final ext = p.extension(lower);
        switch (ext) {
          case '.srt':
          case '.vtt':
          case '.ass':
          case '.ssa':
          case '.sub':
            labels.add('subtitle');
          case '.nfo':
            labels.add('nfo');
          case '.jpg':
          case '.jpeg':
          case '.png':
          case '.webp':
            labels.add('artwork');
          case '.sfv':
          case '.md5':
          case '.sha256':
            labels.add('checksum');
        }
      }
      final sorted = labels.toList(growable: false)..sort();
      return sorted;
    } catch (_) {
      return const [];
    }
  }
}
