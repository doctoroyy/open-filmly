import 'dart:convert';
import 'dart:io';

import '../../data/intelligence/intelligence_asset_repository.dart';
import '../../data/intelligence/media_technical_profile_repository.dart';
import '../../data/models/media.dart';
import 'ai_provider.dart';
import 'media_identity_service.dart';

typedef TechnicalProbeRunner =
    Future<Map<String, dynamic>> Function(String path);

class MediaProbeService {
  MediaProbeService({
    required this.assets,
    required this.profiles,
    this.provider,
    this.runner,
  });

  final IntelligenceAssetRepository assets;
  final MediaTechnicalProfileRepository profiles;
  final AiProvider? provider;
  final TechnicalProbeRunner? runner;

  Future<MediaTechnicalProfile> probeMedia(
    Media media, {
    bool force = false,
  }) async {
    final path = _localPath(media);
    if (path == null) {
      throw StateError('网络来源暂不支持本机技术检测');
    }
    if (!await File(path).exists()) {
      throw StateError('本地文件当前不可访问');
    }

    final identity = await MediaIdentityService.fromFile(
      path: path,
      fileHash: media.fileHash,
    );
    final cached = await profiles.getByAssetId(identity.identityKey);
    if (!force && cached?.succeeded == true && cached!.probeVersion >= 2) {
      return cached;
    }

    final existingAsset = await assets.getById(identity.identityKey);
    await assets.upsert(
      identity: identity,
      mediaId: media.id,
      status: existingAsset?.status ?? 'pending',
      durationMs: existingAsset?.durationMs,
    );

    try {
      final payload = await _runProbe(path);
      final profile = parseProfile(
        payload,
        assetId: identity.identityKey,
        mediaId: media.id,
      );
      await profiles.upsert(profile);
      await assets.upsert(
        identity: identity,
        mediaId: media.id,
        status: existingAsset?.status ?? 'pending',
        durationMs: profile.durationMs,
      );
      return profile;
    } catch (_) {
      final failed = MediaTechnicalProfile(
        id: identity.identityKey,
        assetId: identity.identityKey,
        mediaId: media.id,
        status: 'failed',
        probeVersion: 2,
        error: 'ffprobe 不可用或无法读取该媒体',
        probedAt: DateTime.now(),
      );
      await profiles.upsert(failed);
      return failed;
    }
  }

  Future<Map<String, dynamic>> _runProbe(String path) async {
    final custom = runner;
    if (custom != null) return custom(path);
    final localProvider = provider;
    if (localProvider != null) return localProvider.probe(path);
    return ProcessFfprobeRunner().call(path);
  }

  static MediaTechnicalProfile parseProfile(
    Map<String, dynamic> payload, {
    required String assetId,
    required String mediaId,
  }) {
    final format = _stringMap(payload['format']);
    final streams = payload['streams'] is List
        ? (payload['streams'] as List)
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList(growable: false)
        : const <Map<String, dynamic>>[];
    final video = streams.cast<Map<String, dynamic>?>().firstWhere(
      (item) => item?['codec_type']?.toString() == 'video',
      orElse: () => null,
    );
    final audio = streams
        .where((item) => item['codec_type']?.toString() == 'audio')
        .map((item) => _track(item, 'audio'))
        .toList(growable: false);
    final subtitles = streams
        .where((item) => item['codec_type']?.toString() == 'subtitle')
        .map((item) => _track(item, 'subtitle'))
        .toList(growable: false);
    final attachments = streams
        .where((item) => item['codec_type']?.toString() == 'attachment')
        .map(_attachment)
        .toList(growable: false);

    final durationSeconds =
        _asDouble(format['duration']) ?? _asDouble(video?['duration']);
    return MediaTechnicalProfile(
      id: assetId,
      assetId: assetId,
      mediaId: mediaId,
      status: 'succeeded',
      probeVersion: 2,
      container: format['format_name']?.toString(),
      durationMs: durationSeconds == null
          ? null
          : (durationSeconds * 1000).round(),
      videoCodec: video?['codec_name']?.toString(),
      videoProfile: video?['profile']?.toString(),
      videoLevel: _asInt(video?['level']),
      width: _asInt(video?['width']),
      height: _asInt(video?['height']),
      pixelFormat: video?['pix_fmt']?.toString(),
      colorTransfer: video?['color_transfer']?.toString(),
      colorPrimaries: video?['color_primaries']?.toString(),
      colorSpace: video?['color_space']?.toString(),
      bitDepth: _bitDepth(video),
      bitRate: _asInt(format['bit_rate']) ?? _asInt(video?['bit_rate']),
      frameRate: _frameRate(video?['avg_frame_rate'] ?? video?['r_frame_rate']),
      audioTracks: audio,
      subtitleTracks: subtitles,
      attachments: attachments,
      probedAt: DateTime.now(),
    );
  }

  static MediaTechnicalTrack _track(Map<String, dynamic> stream, String kind) {
    final tags = _stringMap(stream['tags']);
    final disposition = _stringMap(stream['disposition']);
    return MediaTechnicalTrack(
      kind: kind,
      codec: stream['codec_name']?.toString() ?? '',
      language: tags['language']?.toString() ?? '',
      title: tags['title']?.toString() ?? '',
      channels: _asInt(stream['channels']),
      channelLayout: stream['channel_layout']?.toString() ?? '',
      isDefault: _asInt(disposition['default']) == 1,
      isForced: _asInt(disposition['forced']) == 1,
    );
  }

  static MediaTechnicalAttachment _attachment(Map<String, dynamic> stream) {
    final tags = _stringMap(stream['tags']);
    return MediaTechnicalAttachment(
      codec: stream['codec_name']?.toString() ?? '',
      fileName: tags['filename']?.toString() ?? '',
      mimeType: tags['mimetype']?.toString() ?? '',
    );
  }

  static int? _bitDepth(Map<String, dynamic>? video) {
    final explicit = _asInt(video?['bits_per_raw_sample']);
    if (explicit != null && explicit > 0) return explicit;
    final pixelFormat = video?['pix_fmt']?.toString() ?? '';
    final match = RegExp(r'(?:p|le|be)(10|12|14|16)').firstMatch(pixelFormat);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  String? _localPath(Media media) {
    final raw = (media.fullPath?.trim().isNotEmpty == true)
        ? media.fullPath!.trim()
        : media.path.trim();
    if (raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri?.scheme == 'file') return uri!.toFilePath();
    if (uri?.hasScheme == true) return null;
    return raw;
  }
}

class ProcessFfprobeRunner {
  ProcessFfprobeRunner({this.executable});

  final String? executable;

  Future<Map<String, dynamic>> call(String path) async {
    final command = await _resolveExecutable();
    final result = await Process.run(command, [
      '-v',
      'quiet',
      '-print_format',
      'json',
      '-show_format',
      '-show_streams',
      path,
    ]).timeout(const Duration(seconds: 45));
    if (result.exitCode != 0) {
      throw StateError('ffprobe exited with ${result.exitCode}');
    }
    final decoded = jsonDecode(result.stdout.toString());
    if (decoded is! Map) {
      throw const FormatException('ffprobe returned an invalid payload');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<String> _resolveExecutable() async {
    final configured = executable?.trim() ?? '';
    if (configured.isNotEmpty && await File(configured).exists()) {
      return configured;
    }
    for (final candidate in const [
      '/opt/homebrew/bin/ffprobe',
      '/usr/local/bin/ffprobe',
      '/usr/bin/ffprobe',
    ]) {
      if (await File(candidate).exists()) return candidate;
    }
    final which = await Process.run('/usr/bin/which', ['ffprobe']);
    final value = which.stdout.toString().trim();
    if (which.exitCode == 0 && value.isNotEmpty) return value;
    throw StateError('ffprobe is not installed');
  }
}

Map<String, dynamic> _stringMap(Object? value) => value is Map
    ? value.map((key, value) => MapEntry(key.toString(), value))
    : const {};

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

double? _asDouble(Object? value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '');
}

double? _frameRate(Object? value) {
  final raw = value?.toString().trim() ?? '';
  if (raw.isEmpty || raw == '0/0') return null;
  final parts = raw.split('/');
  if (parts.length == 2) {
    final numerator = double.tryParse(parts[0]);
    final denominator = double.tryParse(parts[1]);
    if (numerator == null || denominator == null || denominator == 0) {
      return null;
    }
    return numerator / denominator;
  }
  return double.tryParse(raw);
}
