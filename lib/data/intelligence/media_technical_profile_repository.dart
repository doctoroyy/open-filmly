import 'dart:convert';

import 'package:drift/drift.dart';

import 'intelligence_database.dart';

class MediaTechnicalTrack {
  const MediaTechnicalTrack({
    required this.kind,
    required this.codec,
    this.language = '',
    this.title = '',
    this.channels,
    this.channelLayout = '',
    this.isDefault = false,
    this.isForced = false,
  });

  final String kind;
  final String codec;
  final String language;
  final String title;
  final int? channels;
  final String channelLayout;
  final bool isDefault;
  final bool isForced;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'codec': codec,
    if (language.isNotEmpty) 'language': language,
    if (title.isNotEmpty) 'title': title,
    if (channels != null) 'channels': channels,
    if (channelLayout.isNotEmpty) 'channelLayout': channelLayout,
    if (isDefault) 'default': true,
    if (isForced) 'forced': true,
  };

  factory MediaTechnicalTrack.fromJson(Map<String, dynamic> json) {
    return MediaTechnicalTrack(
      kind: json['kind']?.toString() ?? '',
      codec: json['codec']?.toString() ?? '',
      language: json['language']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      channels: _asInt(json['channels']),
      channelLayout: json['channelLayout']?.toString() ?? '',
      isDefault: json['default'] == true,
      isForced: json['forced'] == true,
    );
  }
}

class MediaTechnicalAttachment {
  const MediaTechnicalAttachment({
    this.codec = '',
    this.fileName = '',
    this.mimeType = '',
  });

  final String codec;
  final String fileName;
  final String mimeType;

  bool get isFont {
    final mime = mimeType.toLowerCase();
    final name = fileName.toLowerCase();
    return mime.startsWith('font/') ||
        mime.contains('truetype') ||
        mime.contains('opentype') ||
        name.endsWith('.ttf') ||
        name.endsWith('.otf') ||
        name.endsWith('.ttc');
  }

  Map<String, dynamic> toJson() => {
    if (codec.isNotEmpty) 'codec': codec,
    if (fileName.isNotEmpty) 'fileName': fileName,
    if (mimeType.isNotEmpty) 'mimeType': mimeType,
  };

  factory MediaTechnicalAttachment.fromJson(Map<String, dynamic> json) {
    return MediaTechnicalAttachment(
      codec: json['codec']?.toString() ?? '',
      fileName: json['fileName']?.toString() ?? '',
      mimeType: json['mimeType']?.toString() ?? '',
    );
  }
}

class MediaTechnicalProfile {
  const MediaTechnicalProfile({
    required this.id,
    required this.assetId,
    this.mediaId,
    required this.status,
    this.probeVersion = 2,
    this.container,
    this.durationMs,
    this.videoCodec,
    this.videoProfile,
    this.videoLevel,
    this.width,
    this.height,
    this.pixelFormat,
    this.colorTransfer,
    this.colorPrimaries,
    this.colorSpace,
    this.bitDepth,
    this.bitRate,
    this.frameRate,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    this.attachments = const [],
    this.error,
    required this.probedAt,
  });

  final String id;
  final String assetId;
  final String? mediaId;
  final String status;
  final int probeVersion;
  final String? container;
  final int? durationMs;
  final String? videoCodec;
  final String? videoProfile;
  final int? videoLevel;
  final int? width;
  final int? height;
  final String? pixelFormat;
  final String? colorTransfer;
  final String? colorPrimaries;
  final String? colorSpace;
  final int? bitDepth;
  final int? bitRate;
  final double? frameRate;
  final List<MediaTechnicalTrack> audioTracks;
  final List<MediaTechnicalTrack> subtitleTracks;
  final List<MediaTechnicalAttachment> attachments;
  final String? error;
  final DateTime probedAt;

  bool get succeeded => status == 'succeeded';
  bool get hasEmbeddedSubtitles => subtitleTracks.isNotEmpty;
  int get embeddedFontCount =>
      attachments.where((attachment) => attachment.isFont).length;
  bool get isLowResolution => height != null && height! <= 720;
  bool get isHdr {
    final transfer = colorTransfer?.toLowerCase() ?? '';
    return transfer == 'smpte2084' || transfer == 'arib-std-b67';
  }

  String get resolutionLabel {
    if (width == null || height == null) return '未知分辨率';
    return '$width×$height';
  }
}

class MediaTechnicalProfileRepository {
  MediaTechnicalProfileRepository(this._database);

  final IntelligenceDatabase _database;

  Future<void> upsert(MediaTechnicalProfile profile) async {
    await _database
        .into(_database.mediaTechnicalProfiles)
        .insertOnConflictUpdate(
          MediaTechnicalProfilesCompanion.insert(
            id: profile.id,
            assetId: profile.assetId,
            mediaId: Value(profile.mediaId),
            status: Value(profile.status),
            probeVersion: Value(profile.probeVersion),
            container: Value(profile.container),
            durationMs: Value(profile.durationMs),
            videoCodec: Value(profile.videoCodec),
            videoProfile: Value(profile.videoProfile),
            videoLevel: Value(profile.videoLevel),
            width: Value(profile.width),
            height: Value(profile.height),
            pixelFormat: Value(profile.pixelFormat),
            colorTransfer: Value(profile.colorTransfer),
            colorPrimaries: Value(profile.colorPrimaries),
            colorSpace: Value(profile.colorSpace),
            bitDepth: Value(profile.bitDepth),
            bitRate: Value(profile.bitRate),
            frameRate: Value(profile.frameRate),
            audioTracksJson: Value(
              jsonEncode(
                profile.audioTracks
                    .map((track) => track.toJson())
                    .toList(growable: false),
              ),
            ),
            subtitleTracksJson: Value(
              jsonEncode(
                profile.subtitleTracks
                    .map((track) => track.toJson())
                    .toList(growable: false),
              ),
            ),
            attachmentsJson: Value(
              jsonEncode(
                profile.attachments
                    .map((attachment) => attachment.toJson())
                    .toList(growable: false),
              ),
            ),
            error: Value(profile.error),
            probedAt: profile.probedAt.toIso8601String(),
          ),
        );
  }

  Future<MediaTechnicalProfile?> getByAssetId(String assetId) async {
    final row =
        await (_database.select(_database.mediaTechnicalProfiles)
              ..where((item) => item.assetId.equals(assetId))
              ..orderBy([(item) => OrderingTerm.desc(item.probedAt)])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _toDomain(row);
  }

  Future<MediaTechnicalProfile?> getLatestByMediaId(String mediaId) async {
    final row =
        await (_database.select(_database.mediaTechnicalProfiles)
              ..where((item) => item.mediaId.equals(mediaId))
              ..orderBy([(item) => OrderingTerm.desc(item.probedAt)])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _toDomain(row);
  }

  Future<Map<String, MediaTechnicalProfile>> latestByMediaId() async {
    final rows = await (_database.select(
      _database.mediaTechnicalProfiles,
    )..orderBy([(item) => OrderingTerm.desc(item.probedAt)])).get();
    final result = <String, MediaTechnicalProfile>{};
    for (final row in rows) {
      final mediaId = row.mediaId;
      if (mediaId == null || mediaId.isEmpty || result.containsKey(mediaId)) {
        continue;
      }
      result[mediaId] = _toDomain(row);
    }
    return result;
  }

  MediaTechnicalProfile _toDomain(MediaTechnicalProfileRow row) {
    return MediaTechnicalProfile(
      id: row.id,
      assetId: row.assetId,
      mediaId: row.mediaId,
      status: row.status,
      probeVersion: row.probeVersion,
      container: row.container,
      durationMs: row.durationMs,
      videoCodec: row.videoCodec,
      videoProfile: row.videoProfile,
      videoLevel: row.videoLevel,
      width: row.width,
      height: row.height,
      pixelFormat: row.pixelFormat,
      colorTransfer: row.colorTransfer,
      colorPrimaries: row.colorPrimaries,
      colorSpace: row.colorSpace,
      bitDepth: row.bitDepth,
      bitRate: row.bitRate,
      frameRate: row.frameRate,
      audioTracks: _tracks(row.audioTracksJson),
      subtitleTracks: _tracks(row.subtitleTracksJson),
      attachments: _attachments(row.attachmentsJson),
      error: row.error,
      probedAt:
          DateTime.tryParse(row.probedAt) ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  List<MediaTechnicalTrack> _tracks(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map(
            (item) =>
                MediaTechnicalTrack.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  List<MediaTechnicalAttachment> _attachments(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map(
            (item) => MediaTechnicalAttachment.fromJson(
              Map<String, dynamic>.from(item),
            ),
          )
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }
}

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}
