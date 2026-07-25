import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/intelligence/intelligence_asset_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/intelligence/media_technical_profile_repository.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/data/repositories/playback_progress_repository.dart';
import 'package:open_filmly/services/intelligence/agent_tools.dart';
import 'package:open_filmly/services/intelligence/library_health_service.dart';
import 'package:open_filmly/services/intelligence/media_probe_service.dart';
import 'package:open_filmly/services/intelligence/playback_compatibility_service.dart';

void main() {
  test('parses and caches ffprobe video, audio, and subtitle tracks', () async {
    final core = AppDatabase(NativeDatabase.memory());
    final intelligence = IntelligenceDatabase.inMemory();
    final fixture = await Directory.systemTemp.createTemp('filmly-probe-');
    addTearDown(core.close);
    addTearDown(intelligence.close);
    addTearDown(() => fixture.delete(recursive: true));

    final source = File('${fixture.path}/Verified.720p.mkv');
    await source.writeAsString('video');
    final media = Media(
      id: 'verified-probe',
      title: 'Verified 720p',
      year: '2026',
      type: MediaType.movie,
      path: source.path,
      fullPath: source.path,
    );
    final mediaRepository = MediaRepository(core);
    await mediaRepository.upsert(media);

    var calls = 0;
    final profiles = MediaTechnicalProfileRepository(intelligence);
    final service = MediaProbeService(
      assets: IntelligenceAssetRepository(intelligence),
      profiles: profiles,
      runner: (path) async {
        calls++;
        expect(path, source.path);
        return {
          'format': {
            'format_name': 'matroska,webm',
            'duration': '120.5',
            'bit_rate': '18500000',
          },
          'streams': [
            {
              'codec_type': 'video',
              'codec_name': 'hevc',
              'profile': 'Main 10',
              'level': 153,
              'width': 1920,
              'height': 1080,
              'r_frame_rate': '24000/1001',
              'pix_fmt': 'yuv420p10le',
              'color_transfer': 'smpte2084',
              'color_primaries': 'bt2020',
              'color_space': 'bt2020nc',
            },
            {
              'codec_type': 'audio',
              'codec_name': 'eac3',
              'channels': 6,
              'channel_layout': '5.1(side)',
              'tags': {'language': 'zho', 'title': '国语'},
              'disposition': {'default': 1},
            },
            {
              'codec_type': 'subtitle',
              'codec_name': 'ass',
              'tags': {'language': 'zho', 'title': '简体中文'},
              'disposition': {'forced': 0},
            },
            {
              'codec_type': 'attachment',
              'codec_name': 'ttf',
              'tags': {
                'filename': 'SourceHanSansSC.ttf',
                'mimetype': 'application/x-truetype-font',
              },
            },
          ],
        };
      },
    );

    final first = await service.probeMedia(media);
    final cached = await service.probeMedia(media);

    expect(calls, 1);
    expect(cached.id, first.id);
    expect(first.resolutionLabel, '1920×1080');
    expect(first.videoCodec, 'hevc');
    expect(first.videoProfile, 'Main 10');
    expect(first.videoLevel, 153);
    expect(first.bitDepth, 10);
    expect(first.isHdr, isTrue);
    expect(first.colorPrimaries, 'bt2020');
    expect(first.colorSpace, 'bt2020nc');
    expect(first.bitRate, 18500000);
    expect(first.frameRate, closeTo(23.976, 0.001));
    expect(first.probeVersion, 2);
    expect(first.durationMs, 120500);
    expect(first.audioTracks.single.language, 'zho');
    expect(first.audioTracks.single.channels, 6);
    expect(first.subtitleTracks.single.codec, 'ass');
    expect(first.hasEmbeddedSubtitles, isTrue);
    expect(first.attachments.single.fileName, 'SourceHanSansSC.ttf');
    expect(first.embeddedFontCount, 1);
    expect(
      (await profiles.getLatestByMediaId(media.id))?.resolutionLabel,
      '1920×1080',
    );

    final report = await LibraryHealthService(
      mediaRepository: mediaRepository,
      technicalProfiles: profiles,
    ).inspect();
    expect(
      report.findings.where(
        (item) =>
            item.mediaId == media.id &&
            (item.category == LibraryHealthCategory.quality ||
                item.category == LibraryHealthCategory.subtitles),
      ),
      isEmpty,
    );

    final payload = await AgentTools.execute(
      name: 'inspect_media_technical',
      arguments: const {
        'query': 'Verified 720p',
        'targetPlatform': 'macos',
        'symptom': 'stutter',
      },
      mediaRepository: mediaRepository,
      progressRepository: PlaybackProgressRepository(core),
      mediaProbeService: service,
    );
    final item = (payload['items'] as List).single as Map;
    final diagnosis = item['playbackDiagnosis'] as Map;
    final symptomAssessment = diagnosis['symptomAssessment'] as Map;
    final advisoryCodes = (diagnosis['advisories'] as List)
        .cast<Map>()
        .map((advisory) => advisory['code'])
        .toSet();
    expect(
      advisoryCodes,
      containsAll({
        'hdr-output-path',
        'surround-output',
        'styled-subtitle-fonts',
      }),
    );
    expect(symptomAssessment['supportedByProfile'], isFalse);
  });

  test(
    'confirmed low resolution and absent embedded subtitles are grounded',
    () {
      final profile = MediaProbeService.parseProfile(
        {
          'format': {'format_name': 'matroska', 'duration': '60'},
          'streams': [
            {
              'codec_type': 'video',
              'codec_name': 'h264',
              'width': 1280,
              'height': 720,
              'pix_fmt': 'yuv420p',
            },
            {'codec_type': 'audio', 'codec_name': 'aac', 'channels': 2},
          ],
        },
        assetId: 'asset',
        mediaId: 'media',
      );

      expect(profile.isLowResolution, isTrue);
      expect(profile.hasEmbeddedSubtitles, isFalse);
      expect(profile.subtitleTracks, isEmpty);
    },
  );

  test(
    'classifies same-edition encodes separately from alternate editions',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      addTearDown(core.close);
      addTearDown(intelligence.close);

      final mediaRepository = MediaRepository(core);
      for (final media in const [
        Media(
          id: 'encode-a',
          title: 'Same Film',
          year: '2020',
          type: MediaType.movie,
          path: '/offline/Same.Film.1080p.mkv',
          detailsJson: '{"tmdbId":100}',
        ),
        Media(
          id: 'encode-b',
          title: 'Same Film',
          year: '2020',
          type: MediaType.movie,
          path: '/offline/Same.Film.4K.mkv',
          detailsJson: '{"tmdbId":100}',
        ),
        Media(
          id: 'edition-a',
          title: 'Long Film',
          year: '2021',
          type: MediaType.movie,
          path: '/offline/Long.Film.Theatrical.mkv',
          detailsJson: '{"tmdbId":200}',
        ),
        Media(
          id: 'edition-b',
          title: 'Long Film',
          year: '2021',
          type: MediaType.movie,
          path: '/offline/Long.Film.Extended.mkv',
          detailsJson: '{"tmdbId":200}',
        ),
      ]) {
        await mediaRepository.upsert(media);
      }

      final profiles = MediaTechnicalProfileRepository(intelligence);
      Future<void> put(
        String mediaId,
        int durationMs,
        String codec,
        int height,
      ) {
        return profiles.upsert(
          MediaTechnicalProfile(
            id: 'asset-$mediaId',
            assetId: 'asset-$mediaId',
            mediaId: mediaId,
            status: 'succeeded',
            durationMs: durationMs,
            videoCodec: codec,
            width: height == 2160 ? 3840 : 1920,
            height: height,
            probedAt: DateTime.utc(2026, 7, 25),
          ),
        );
      }

      await put('encode-a', 7200000, 'h264', 1080);
      await put('encode-b', 7205000, 'hevc', 2160);
      await put('edition-a', 7200000, 'h264', 1080);
      await put('edition-b', 7800000, 'h264', 1080);

      final report = await LibraryHealthService(
        mediaRepository: mediaRepository,
        technicalProfiles: profiles,
      ).inspect();
      final duplicates = report.findings.where(
        (item) => item.category == LibraryHealthCategory.duplicates,
      );

      expect(
        duplicates
            .where((item) => item.mediaId.startsWith('encode-'))
            .every((item) => item.detail.contains('不同画质')),
        isTrue,
      );
      expect(
        duplicates
            .where((item) => item.mediaId.startsWith('edition-'))
            .every((item) => item.detail.contains('不同剪辑版')),
        isTrue,
      );
    },
  );

  test('deep duplicate inspection probes a complete local group', () async {
    final core = AppDatabase(NativeDatabase.memory());
    final intelligence = IntelligenceDatabase.inMemory();
    final fixture = await Directory.systemTemp.createTemp(
      'filmly-duplicate-probe-',
    );
    addTearDown(core.close);
    addTearDown(intelligence.close);
    addTearDown(() => fixture.delete(recursive: true));

    final firstFile = File('${fixture.path}/Same.Film.1080p.mkv');
    final secondFile = File('${fixture.path}/Same.Film.2160p.mkv');
    await firstFile.writeAsString('first');
    await secondFile.writeAsString('second');

    final mediaRepository = MediaRepository(core);
    for (final media in [
      Media(
        id: 'deep-a',
        title: 'Same Film',
        year: '2020',
        type: MediaType.movie,
        path: firstFile.path,
        fullPath: firstFile.path,
        detailsJson: '{"tmdbId":300}',
      ),
      Media(
        id: 'deep-b',
        title: 'Same Film',
        year: '2020',
        type: MediaType.movie,
        path: secondFile.path,
        fullPath: secondFile.path,
        detailsJson: '{"tmdbId":300}',
      ),
    ]) {
      await mediaRepository.upsert(media);
    }

    final probe = MediaProbeService(
      assets: IntelligenceAssetRepository(intelligence),
      profiles: MediaTechnicalProfileRepository(intelligence),
      runner: (path) async {
        final is4k = path == secondFile.path;
        return {
          'format': {'format_name': 'matroska', 'duration': '7200'},
          'streams': [
            {
              'codec_type': 'video',
              'codec_name': is4k ? 'hevc' : 'h264',
              'width': is4k ? 3840 : 1920,
              'height': is4k ? 2160 : 1080,
            },
          ],
        };
      },
    );

    final payload = await AgentTools.execute(
      name: 'inspect_media_issues',
      arguments: const {'issueType': 'duplicates', 'verifyWithProbe': true},
      mediaRepository: mediaRepository,
      progressRepository: PlaybackProgressRepository(core),
      mediaProbeService: probe,
    );

    expect(payload['foundCount'], 1);
    expect(payload['affectedFileCount'], 2);
    expect(payload['probeAttemptedCount'], 2);
    expect(payload['probeSucceededCount'], 2);
    expect(payload['classifiedGroupCount'], 1);
    expect(
      ((payload['items'] as List).single as Map)['diagnosis'],
      DuplicateDiagnosis.differentQuality.name,
    );
    expect(
      ((payload['items'] as List).single as Map)['issue'],
      contains('不同画质'),
    );
  });

  test(
    'recognizes one source imported through SMB and a mounted volume',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      addTearDown(core.close);
      final mediaRepository = MediaRepository(core);

      for (final media in const [
        Media(
          id: 'stranger-smb',
          title: '怪奇物语',
          year: '2016',
          type: MediaType.tv,
          path: 'tv:smb:opaque-source:怪奇物语',
          fullPath: 'wd-downloads/aria2-downloads/怪奇物语 1-4季',
          detailsJson: '{"tmdbId":66732}',
        ),
        Media(
          id: 'stranger-volume',
          title: '怪奇物语',
          year: '2016',
          type: MediaType.tv,
          path: '/Volumes/wd-downloads/aria2-downloads/怪奇物语 1-4季',
          fullPath: '/Volumes/wd-downloads/aria2-downloads/怪奇物语 1-4季',
          detailsJson: '{"tmdbId":66732}',
        ),
      ]) {
        await mediaRepository.upsert(media);
      }

      final findings = await LibraryHealthService(
        mediaRepository: mediaRepository,
      ).inspectDuplicates();

      expect(findings.map((item) => item.duplicateDiagnosis).toSet(), {
        DuplicateDiagnosis.sameSourceAlias,
      });
    },
  );

  test(
    'recognizes a numbered episode that inherited an unrelated movie match',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      addTearDown(core.close);
      final mediaRepository = MediaRepository(core);

      for (final media in const [
        Media(
          id: 'angry-men',
          title: '十二怒汉',
          year: '1957',
          type: MediaType.movie,
          path: '/Movies/12.Angry.Men.1957.mkv',
          detailsJson: '{"tmdbId":389}',
        ),
        Media(
          id: 'tang-episode-12',
          title: '十二怒汉',
          year: '1957',
          type: MediaType.movie,
          path: '/Series/唐朝诡事录.4K.内封/12.mkv',
          detailsJson: '{"tmdbId":389}',
        ),
      ]) {
        await mediaRepository.upsert(media);
      }

      final findings = await LibraryHealthService(
        mediaRepository: mediaRepository,
      ).inspectDuplicates();

      expect(findings.map((item) => item.duplicateDiagnosis).toSet(), {
        DuplicateDiagnosis.scrapeMismatch,
      });
    },
  );

  test('recognizes extras that inherited the parent movie identity', () async {
    final core = AppDatabase(NativeDatabase.memory());
    addTearDown(core.close);
    final mediaRepository = MediaRepository(core);

    for (final media in const [
      Media(
        id: 'wall-e-main',
        title: '机器人总动员',
        year: '2008',
        type: MediaType.movie,
        path: '/Movies/Wall-E/Wall-E.2008.mkv',
        detailsJson: '{"tmdbId":10681}',
      ),
      Media(
        id: 'wall-e-extra-a',
        title: '机器人总动员',
        year: '2008',
        type: MediaType.movie,
        path: '/Movies/Wall-E/SP.BURN-E.2008.mkv',
        detailsJson: '{"tmdbId":10681}',
      ),
      Media(
        id: 'wall-e-extra-b',
        title: '机器人总动员',
        year: '2008',
        type: MediaType.movie,
        path: '/Movies/Wall-E/SP.Presto.2008.mkv',
        detailsJson: '{"tmdbId":10681}',
      ),
    ]) {
      await mediaRepository.upsert(media);
    }

    final findings = await LibraryHealthService(
      mediaRepository: mediaRepository,
    ).inspectDuplicates();

    expect(findings.map((item) => item.duplicateDiagnosis).toSet(), {
      DuplicateDiagnosis.relatedExtra,
    });
  });

  test('recognizes conflicting sequel parts as a scrape mismatch', () async {
    final core = AppDatabase(NativeDatabase.memory());
    addTearDown(core.close);
    final mediaRepository = MediaRepository(core);

    for (final media in const [
      Media(
        id: 'deathly-hallows-1',
        title: '哈利·波特与死亡圣器（上）',
        year: '2010',
        type: MediaType.movie,
        path: '/Movies/Harry.Potter.Deathly.Hallows.Part.1.2010.mkv',
        detailsJson: '{"tmdbId":12444}',
      ),
      Media(
        id: 'deathly-hallows-2',
        title: '哈利·波特与死亡圣器（上）',
        year: '2010',
        type: MediaType.movie,
        path: '/Movies/Harry.Potter.Deathly.Hallows.Part.2.2011.mkv',
        detailsJson: '{"tmdbId":12444}',
      ),
    ]) {
      await mediaRepository.upsert(media);
    }

    final findings = await LibraryHealthService(
      mediaRepository: mediaRepository,
    ).inspectDuplicates();

    expect(findings.map((item) => item.duplicateDiagnosis).toSet(), {
      DuplicateDiagnosis.scrapeMismatch,
    });
  });

  test('explains grounded HDR, decode, surround, and ASS font risks', () {
    final profile = MediaProbeService.parseProfile(
      {
        'format': {'format_name': 'matroska', 'duration': '7200'},
        'streams': [
          {
            'codec_type': 'video',
            'codec_name': 'hevc',
            'width': 3840,
            'height': 2160,
            'pix_fmt': 'yuv420p10le',
            'color_transfer': 'smpte2084',
          },
          {
            'codec_type': 'audio',
            'codec_name': 'truehd',
            'channels': 8,
            'channel_layout': '7.1',
            'tags': {'language': 'eng'},
          },
          {
            'codec_type': 'subtitle',
            'codec_name': 'ass',
            'tags': {'language': 'zho', 'title': '简体中文'},
          },
        ],
      },
      assetId: 'compatibility-asset',
      mediaId: 'compatibility-media',
    );

    final diagnosis = const PlaybackCompatibilityService().analyze(
      profile,
      target: PlaybackTarget.macos,
      targetLanguage: 'zh-CN',
      symptom: PlaybackSymptom.stutter,
    );

    expect(
      diagnosis.advisories.map((item) => item.code).toSet(),
      containsAll({
        'hdr-output-path',
        'high-decode-load',
        'surround-output',
        'styled-subtitle-fonts',
      }),
    );
    expect(diagnosis.symptomAssessment?.supportedByProfile, isTrue);
    expect(diagnosis.symptomAssessment?.summary, contains('高解码负载'));
  });

  test('explains image subtitles and missing language tags', () {
    final profile = MediaProbeService.parseProfile(
      {
        'format': {'format_name': 'matroska', 'duration': '3600'},
        'streams': [
          {
            'codec_type': 'video',
            'codec_name': 'h264',
            'width': 1920,
            'height': 1080,
          },
          {'codec_type': 'audio', 'codec_name': 'aac', 'channels': 2},
          {'codec_type': 'subtitle', 'codec_name': 'hdmv_pgs_subtitle'},
        ],
      },
      assetId: 'image-subtitle-asset',
      mediaId: 'image-subtitle-media',
    );

    final diagnosis = const PlaybackCompatibilityService().analyze(
      profile,
      target: PlaybackTarget.macos,
      targetLanguage: 'zh-CN',
    );

    expect(
      diagnosis.advisories.map((item) => item.code).toSet(),
      containsAll({
        'image-subtitle-ocr',
        'missing-track-language',
        'preferred-subtitle-not-confirmed',
      }),
    );
  });
}
