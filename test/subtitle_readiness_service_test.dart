import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/intelligence/media_technical_profile_repository.dart';
import 'package:open_filmly/services/intelligence/subtitle_readiness_service.dart';
import 'package:open_filmly/services/playback/external_subtitle_finder.dart';

void main() {
  const service = SubtitleReadinessService();

  test('accepts a tagged Chinese text subtitle as search-ready', () {
    final assessment = service.assess(
      _profile(
        subtitles: const [
          MediaTechnicalTrack(
            kind: 'subtitle',
            codec: 'ass',
            language: 'zho',
            title: '简体中文',
          ),
        ],
      ),
      sidecars: const [],
      targetLanguage: 'zh-CN',
    );

    expect(assessment.state, SubtitleReadinessState.ready);
    expect(assessment.isSearchReady, isTrue);
  });

  test('does not treat a PGS subtitle as searchable text', () {
    final assessment = service.assess(
      _profile(
        subtitles: const [
          MediaTechnicalTrack(
            kind: 'subtitle',
            codec: 'hdmv_pgs_subtitle',
            language: 'zho',
          ),
        ],
      ),
      sidecars: const [],
      targetLanguage: 'zh-CN',
    );

    expect(assessment.state, SubtitleReadinessState.imageOnly);
    expect(assessment.isSearchReady, isFalse);
    expect(assessment.recommendation, contains('OCR'));
  });

  test('does not treat a forced text track as complete dialogue coverage', () {
    final assessment = service.assess(
      _profile(
        subtitles: const [
          MediaTechnicalTrack(
            kind: 'subtitle',
            codec: 'ass',
            language: 'zho',
            title: '简体中文 Forced',
            isForced: true,
          ),
        ],
      ),
      sidecars: const [],
      targetLanguage: 'zh-CN',
    );

    expect(assessment.state, SubtitleReadinessState.forcedOnly);
    expect(assessment.isSearchReady, isFalse);
    expect(assessment.summary, contains('强制字幕'));
    expect(assessment.recommendation, contains('完整'));
  });

  test('marks an untagged text sidecar as language-unverified', () {
    final assessment = service.assess(
      _profile(),
      sidecars: const [
        ExternalSubtitleFile(path: '/Movies/Film.srt', label: '外挂 · Film.srt'),
      ],
      targetLanguage: 'zh-CN',
    );

    expect(assessment.state, SubtitleReadinessState.languageUnverified);
    expect(assessment.isSearchReady, isTrue);
  });

  test('accepts direct text-sidecar evidence without a technical profile', () {
    final tagged = service.assess(
      null,
      sidecars: const [
        ExternalSubtitleFile(
          path: '/Movies/Film.zh-CN.srt',
          label: '外挂 · 简体中文',
          languageHint: 'zh-cn',
        ),
      ],
      targetLanguage: 'zh-CN',
    );
    final untagged = service.assess(
      null,
      sidecars: const [
        ExternalSubtitleFile(path: '/Movies/Film.srt', label: '外挂 · Film.srt'),
      ],
      targetLanguage: 'zh-CN',
    );

    expect(tagged.state, SubtitleReadinessState.ready);
    expect(tagged.isSearchReady, isTrue);
    expect(untagged.state, SubtitleReadinessState.languageUnverified);
    expect(untagged.isSearchReady, isTrue);
  });

  test('confirms missing target text subtitle after a complete probe', () {
    final assessment = service.assess(
      _profile(),
      sidecars: const [],
      targetLanguage: 'zh-CN',
    );

    expect(assessment.state, SubtitleReadinessState.missing);
    expect(assessment.isSearchReady, isFalse);
  });
}

MediaTechnicalProfile _profile({
  List<MediaTechnicalTrack> subtitles = const [],
}) {
  return MediaTechnicalProfile(
    id: 'asset',
    assetId: 'asset',
    mediaId: 'media',
    status: 'succeeded',
    probeVersion: 2,
    subtitleTracks: subtitles,
    probedAt: DateTime.utc(2026, 7, 25),
  );
}
