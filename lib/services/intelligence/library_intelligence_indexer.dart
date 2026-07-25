import 'dart:io';

import '../../data/intelligence/intelligence_asset_repository.dart';
import '../../data/models/media.dart';
import '../../data/repositories/media_repository.dart';
import '../playback/external_subtitle_finder.dart';
import 'content_segment_service.dart';
import 'local_embedding_service.dart';
import 'media_identity_service.dart';
import 'subtitle_ingest_service.dart';
import 'transcript_service.dart';

class LibraryIndexProgress {
  const LibraryIndexProgress({
    required this.scanned,
    required this.indexed,
    required this.withTranscripts,
    required this.skipped,
    required this.errors,
  });

  final int scanned;
  final int indexed;
  final int withTranscripts;
  final int skipped;
  final List<String> errors;
}

enum IntelligenceIndexState {
  current,
  missing,
  stale,
  unsupported,
  unavailable,
}

class IntelligenceIndexAssessment {
  const IntelligenceIndexAssessment({
    required this.state,
    required this.reason,
  });

  final IntelligenceIndexState state;
  final String reason;

  bool get needsRepair =>
      state == IntelligenceIndexState.missing ||
      state == IntelligenceIndexState.stale;

  bool get canRepair => state != IntelligenceIndexState.unsupported;
}

/// Turns an ordinary media library into a searchable personal media graph by
/// registering stable asset identities and ingesting already-available local
/// subtitle sidecars. No cloud call is required.
class LibraryIntelligenceIndexer {
  LibraryIntelligenceIndexer({
    required this.mediaRepository,
    required this.assets,
    required this.transcripts,
    required this.ingest,
    required this.contentSegments,
    required this.embeddings,
  });

  final MediaRepository mediaRepository;
  final IntelligenceAssetRepository assets;
  final TranscriptService transcripts;
  final SubtitleIngestService ingest;
  final ContentSegmentService contentSegments;
  final LocalEmbeddingService embeddings;

  Future<LibraryIndexProgress> indexLibrary({
    int limit = 200,
    void Function(int done, int total)? onProgress,
  }) async {
    final media = await mediaRepository.browse(deduplicateShows: false);
    final targets = media.take(limit).toList(growable: false);
    var indexed = 0;
    var withTranscripts = 0;
    var skipped = 0;
    final errors = <String>[];

    for (var i = 0; i < targets.length; i++) {
      onProgress?.call(i, targets.length);
      try {
        final result = await indexMedia(targets[i]);
        if (result == null) {
          skipped += 1;
        } else {
          indexed += 1;
          if (result > 0) withTranscripts += 1;
        }
      } catch (error) {
        errors.add('${targets[i].title}: $error');
      }
    }
    onProgress?.call(targets.length, targets.length);
    return LibraryIndexProgress(
      scanned: targets.length,
      indexed: indexed,
      withTranscripts: withTranscripts,
      skipped: skipped,
      errors: errors,
    );
  }

  /// Returns transcript line count when indexed, or null when skipped.
  Future<int?> indexMedia(Media media) async {
    final path = _localPath(media);
    if (path == null) return null;
    final file = File(path);
    if (!await file.exists()) return null;

    final identity = await MediaIdentityService.fromFile(
      path: path,
      fileHash: media.fileHash,
    );
    await assets.upsert(
      identity: identity,
      mediaId: media.id,
      status: 'indexing',
    );

    try {
      final existing = await transcripts.getByAsset(identity.identityKey);
      var segmentCount = existing.length;
      if (segmentCount == 0) {
        final sidecars = await ExternalSubtitleFinder.findFor(path);
        if (sidecars.isEmpty) {
          await contentSegments.rebuildFromTranscripts(identity.identityKey);
          await embeddings.rebuildFromTranscripts(identity.identityKey);
          await assets.upsert(
            identity: identity,
            mediaId: media.id,
            status: 'indexed',
          );
          return 0;
        }
        final preferred = sidecars.first;
        segmentCount = await ingest.ingestFile(
          assetId: identity.identityKey,
          path: preferred.path,
          language: preferred.languageHint ?? '',
        );
      }

      await contentSegments.rebuildFromTranscripts(identity.identityKey);
      await embeddings.rebuildFromTranscripts(identity.identityKey);
      await assets.upsert(
        identity: identity,
        mediaId: media.id,
        status: 'indexed',
      );
      return segmentCount;
    } catch (_) {
      await assets.upsert(
        identity: identity,
        mediaId: media.id,
        status: 'failed',
      );
      rethrow;
    }
  }

  Future<IntelligenceIndexAssessment> assessMedia(Media media) async {
    final path = _localPath(media);
    if (path == null) {
      return const IntelligenceIndexAssessment(
        state: IntelligenceIndexState.unsupported,
        reason: '网络来源暂不支持本机索引修复',
      );
    }
    if (!await File(path).exists()) {
      return const IntelligenceIndexAssessment(
        state: IntelligenceIndexState.unavailable,
        reason: '本地文件当前不可访问',
      );
    }

    try {
      final identity = await MediaIdentityService.fromFile(
        path: path,
        fileHash: media.fileHash,
      );
      final asset = await assets.getById(identity.identityKey);
      if (asset == null) {
        return const IntelligenceIndexAssessment(
          state: IntelligenceIndexState.missing,
          reason: '尚未建立当前文件版本的 AI 索引',
        );
      }
      if (asset.status != 'indexed') {
        return IntelligenceIndexAssessment(
          state: IntelligenceIndexState.stale,
          reason: '索引状态为 ${asset.status}，需要重新建立',
        );
      }

      final transcriptCount = (await transcripts.getByAsset(asset.id)).length;
      final contentCount = await contentSegments.countByAsset(asset.id);
      final embeddingCount = await embeddings.countByAsset(asset.id);
      if (transcriptCount == 0) {
        final sidecars = await ExternalSubtitleFinder.findFor(path);
        if (sidecars.isNotEmpty) {
          return const IntelligenceIndexAssessment(
            state: IntelligenceIndexState.stale,
            reason: '发现字幕旁车，但对白索引为空',
          );
        }
        if (contentCount > 0 || embeddingCount > 0) {
          return const IntelligenceIndexAssessment(
            state: IntelligenceIndexState.stale,
            reason: '存在没有对白来源的派生索引',
          );
        }
      } else if (contentCount == 0 || embeddingCount < transcriptCount) {
        return IntelligenceIndexAssessment(
          state: IntelligenceIndexState.stale,
          reason:
              '对白 $transcriptCount 段，场景 $contentCount 段，'
              '向量 $embeddingCount 段，派生索引不完整',
        );
      }

      return IntelligenceIndexAssessment(
        state: IntelligenceIndexState.current,
        reason: transcriptCount == 0
            ? '当前文件已登记，暂未发现可索引字幕'
            : '索引完整，共 $transcriptCount 段对白',
      );
    } catch (_) {
      return const IntelligenceIndexAssessment(
        state: IntelligenceIndexState.unavailable,
        reason: '检查索引时发生本地读取错误',
      );
    }
  }

  Future<Map<String, int>> statusCounts() async {
    final media = await mediaRepository.browse(deduplicateShows: false);
    final allAssets = await assets.list(limit: 100000);
    var withMedia = 0;
    for (final asset in allAssets) {
      if (asset.mediaId != null && asset.mediaId!.isNotEmpty) withMedia += 1;
    }
    // Distinct assets that already have at least one transcript line.
    final transcriptAssets = <String>{};
    for (final asset in allAssets.take(500)) {
      final segments = await transcripts.getByAsset(asset.id);
      if (segments.isNotEmpty) transcriptAssets.add(asset.id);
    }
    return {
      'libraryItems': media.length,
      'intelligenceAssets': allAssets.length,
      'linkedAssets': withMedia,
      'assetsWithTranscripts': transcriptAssets.length,
    };
  }

  String? _localPath(Media media) {
    final raw = (media.fullPath?.trim().isNotEmpty == true)
        ? media.fullPath!.trim()
        : media.path.trim();
    if (raw.isEmpty) return null;
    final parsed = Uri.tryParse(raw);
    if (parsed != null && parsed.hasScheme) {
      if (parsed.scheme == 'file') return parsed.toFilePath();
      return null;
    }
    return raw;
  }
}
