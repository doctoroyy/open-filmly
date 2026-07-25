import 'package:path/path.dart' as p;

import '../../data/intelligence/media_technical_profile_repository.dart';
import '../playback/external_subtitle_finder.dart';

enum SubtitleReadinessState {
  ready,
  languageUnverified,
  forcedOnly,
  imageOnly,
  missing,
  unavailable;

  String get label => switch (this) {
    SubtitleReadinessState.ready => '目标语言文本字幕可用',
    SubtitleReadinessState.languageUnverified => '文本字幕语言待确认',
    SubtitleReadinessState.forcedOnly => '只有强制字幕',
    SubtitleReadinessState.imageOnly => '只有图像字幕',
    SubtitleReadinessState.missing => '缺少目标语言文本字幕',
    SubtitleReadinessState.unavailable => '字幕画像不可用',
  };
}

class SubtitleReadinessAssessment {
  const SubtitleReadinessAssessment({
    required this.state,
    required this.isSearchReady,
    required this.summary,
    required this.recommendation,
  });

  final SubtitleReadinessState state;
  final bool isSearchReady;
  final String summary;
  final String recommendation;

  Map<String, dynamic> toJson() => {
    'state': state.name,
    'stateLabel': state.label,
    'searchReady': isSearchReady,
    'summary': summary,
    'recommendation': recommendation,
  };
}

/// Distinguishes playback subtitle coverage from text-intelligence readiness.
///
/// PGS/VobSub can be perfectly usable for playback but cannot feed dialogue
/// search or translation without OCR. Untagged text remains searchable, while
/// its language must be confirmed before claiming preferred-language coverage.
class SubtitleReadinessService {
  const SubtitleReadinessService();

  SubtitleReadinessAssessment assess(
    MediaTechnicalProfile? profile, {
    required List<ExternalSubtitleFile> sidecars,
    String targetLanguage = 'zh-CN',
  }) {
    final textSidecars = sidecars
        .where((item) => _isTextSidecar(item.path))
        .toList(growable: false);
    final forcedTextSidecars = textSidecars
        .where(_isForcedSidecar)
        .toList(growable: false);
    final targetTextSidecars = textSidecars.where(
      (item) =>
          !_isForcedSidecar(item) &&
          _matchesLanguage(
            '${item.languageHint ?? ''} ${item.label}',
            targetLanguage,
          ),
    );
    final targetForcedTextSidecars = forcedTextSidecars.where(
      (item) => _matchesLanguage(
        '${item.languageHint ?? ''} ${item.label}',
        targetLanguage,
      ),
    );
    final untaggedTextSidecars = textSidecars.where(
      (item) =>
          !_isForcedSidecar(item) &&
          item.languageHint?.trim().isNotEmpty != true,
    );
    final untaggedForcedTextSidecars = forcedTextSidecars.where(
      (item) => item.languageHint?.trim().isNotEmpty != true,
    );

    if (profile?.succeeded != true || profile!.probeVersion < 2) {
      if (targetTextSidecars.isNotEmpty) {
        return SubtitleReadinessAssessment(
          state: SubtitleReadinessState.ready,
          isSearchReady: true,
          summary: '已确认目标语言文本字幕旁车 ${targetTextSidecars.length} 条。',
          recommendation: '可以直接用于播放、全文搜索、翻译和时间轴索引。',
        );
      }
      if (untaggedTextSidecars.isNotEmpty) {
        return SubtitleReadinessAssessment(
          state: SubtitleReadinessState.languageUnverified,
          isSearchReady: true,
          summary: '发现可搜索的文本字幕旁车，但没有足够语言标签确认它是否为 $targetLanguage。',
          recommendation: '先预览一条字幕内容；确认后补充标准语言标签。',
        );
      }
      if (targetForcedTextSidecars.isNotEmpty ||
          untaggedForcedTextSidecars.isNotEmpty) {
        return const SubtitleReadinessAssessment(
          state: SubtitleReadinessState.forcedOnly,
          isSearchReady: false,
          summary: '只发现强制字幕；它通常只覆盖外语对白、招牌或少量片段。',
          recommendation: '保留强制字幕用于播放，并补充一条完整文本字幕用于对白搜索和翻译。',
        );
      }
      return const SubtitleReadinessAssessment(
        state: SubtitleReadinessState.unavailable,
        isSearchReady: false,
        summary: '缺少完整 ffprobe 字幕画像，暂时不能确认内嵌轨道格式和语言。',
        recommendation: '恢复媒体来源并重新执行技术检测。',
      );
    }

    final textTracks = profile.subtitleTracks
        .where((track) => _isTextCodec(track.codec))
        .toList(growable: false);
    final imageTracks = profile.subtitleTracks
        .where((track) => _isImageCodec(track.codec))
        .toList(growable: false);

    final targetTextTracks = textTracks.where(
      (track) =>
          !track.isForced &&
          _matchesLanguage('${track.language} ${track.title}', targetLanguage),
    );
    final targetForcedTextTracks = textTracks.where(
      (track) =>
          track.isForced &&
          _matchesLanguage('${track.language} ${track.title}', targetLanguage),
    );
    if (targetTextTracks.isNotEmpty || targetTextSidecars.isNotEmpty) {
      return SubtitleReadinessAssessment(
        state: SubtitleReadinessState.ready,
        isSearchReady: true,
        summary:
            '已确认目标语言文本字幕：内嵌 ${targetTextTracks.length} 条，'
            '旁车 ${targetTextSidecars.length} 条。',
        recommendation: '可以直接用于播放、全文搜索、翻译和时间轴索引。',
      );
    }

    final untaggedTextTracks = textTracks.where(
      (track) =>
          !track.isForced &&
          track.language.trim().isEmpty &&
          !_hasLanguageHint(track.title),
    );
    if (untaggedTextTracks.isNotEmpty || untaggedTextSidecars.isNotEmpty) {
      return SubtitleReadinessAssessment(
        state: SubtitleReadinessState.languageUnverified,
        isSearchReady: true,
        summary: '发现可搜索的文本字幕，但没有足够语言标签确认它是否为 $targetLanguage。',
        recommendation: '先预览一条字幕内容；确认后补充标准语言标签。',
      );
    }

    final untaggedForcedTextTracks = textTracks.where(
      (track) =>
          track.isForced &&
          track.language.trim().isEmpty &&
          !_hasLanguageHint(track.title),
    );
    if (targetForcedTextTracks.isNotEmpty ||
        targetForcedTextSidecars.isNotEmpty ||
        untaggedForcedTextTracks.isNotEmpty ||
        untaggedForcedTextSidecars.isNotEmpty) {
      return const SubtitleReadinessAssessment(
        state: SubtitleReadinessState.forcedOnly,
        isSearchReady: false,
        summary: '只发现强制字幕；它通常只覆盖外语对白、招牌或少量片段。',
        recommendation: '保留强制字幕用于播放，并补充一条完整文本字幕用于对白搜索和翻译。',
      );
    }

    final targetImages = imageTracks.where(
      (track) =>
          _matchesLanguage('${track.language} ${track.title}', targetLanguage),
    );
    final untaggedImages = imageTracks.where(
      (track) => track.language.trim().isEmpty,
    );
    if (targetImages.isNotEmpty || untaggedImages.isNotEmpty) {
      return SubtitleReadinessAssessment(
        state: SubtitleReadinessState.imageOnly,
        isSearchReady: false,
        summary: '检测到图像字幕，但没有可确认的 $targetLanguage 文本字幕。',
        recommendation: '播放可以继续使用图像字幕；需要搜索、翻译或纠错时先执行 OCR。',
      );
    }

    return SubtitleReadinessAssessment(
      state: SubtitleReadinessState.missing,
      isSearchReady: false,
      summary: '完整技术画像和同目录旁车中都没有可确认的 $targetLanguage 文本字幕。',
      recommendation: '生成或导入目标语言 SRT/VTT/ASS 字幕，并建立时间轴索引。',
    );
  }

  bool _isTextCodec(String codec) {
    return const {
      'subrip',
      'srt',
      'ass',
      'ssa',
      'webvtt',
      'mov_text',
      'text',
      'ttml',
    }.contains(codec.toLowerCase());
  }

  bool _isImageCodec(String codec) {
    final value = codec.toLowerCase();
    return value.contains('pgs') ||
        value == 'dvd_subtitle' ||
        value == 'dvb_subtitle' ||
        value == 'xsub';
  }

  bool _isTextSidecar(String path) {
    return const {
      '.srt',
      '.ass',
      '.ssa',
      '.vtt',
    }.contains(p.extension(path).toLowerCase());
  }

  bool _isForcedSidecar(ExternalSubtitleFile subtitle) {
    final value = '${subtitle.path} ${subtitle.label}'.toLowerCase();
    return RegExp(r'(^|[.\-_\s\[])forced($|[.\-_\s\]])').hasMatch(value);
  }

  bool _matchesLanguage(String value, String targetLanguage) {
    final compact = value.toLowerCase().replaceAll(RegExp(r'[\s_.-]+'), '');
    final target = targetLanguage.toLowerCase();
    if (_isChinese(target)) {
      return const [
        'zh',
        'zho',
        'chi',
        'chs',
        'cht',
        'hans',
        'hant',
        'chinese',
        '中文',
        '简体',
        '繁体',
      ].any(compact.contains);
    }
    if (target.startsWith('en')) {
      return const ['en', 'eng', 'english'].any(compact.contains);
    }
    if (target.startsWith('ja')) {
      return const ['ja', 'jpn', 'japanese', '日本語'].any(compact.contains);
    }
    if (target.startsWith('ko')) {
      return const ['ko', 'kor', 'korean', '한국어'].any(compact.contains);
    }
    return compact.contains(target.replaceAll(RegExp(r'[\s_.-]+'), ''));
  }

  bool _hasLanguageHint(String value) {
    final compact = value.toLowerCase().replaceAll(RegExp(r'[\s_.-]+'), '');
    return const [
      'zh',
      'zho',
      'chi',
      'chs',
      'cht',
      'hans',
      'hant',
      'en',
      'eng',
      'ja',
      'jpn',
      'ko',
      'kor',
      '中文',
      '简体',
      '繁体',
      'english',
    ].any(compact.contains);
  }

  bool _isChinese(String value) =>
      value.startsWith('zh') || value == 'zho' || value == 'chi';
}
