import '../../data/intelligence/media_technical_profile_repository.dart';

enum PlaybackTarget {
  macos,
  windows,
  ios,
  android;

  String get label => switch (this) {
    PlaybackTarget.macos => 'macOS',
    PlaybackTarget.windows => 'Windows',
    PlaybackTarget.ios => 'iOS',
    PlaybackTarget.android => 'Android',
  };

  static PlaybackTarget fromString(String? value) {
    return switch (value?.trim().toLowerCase()) {
      'windows' || 'win' => PlaybackTarget.windows,
      'ios' || 'iphone' || 'ipad' => PlaybackTarget.ios,
      'android' => PlaybackTarget.android,
      _ => PlaybackTarget.macos,
    };
  }
}

enum PlaybackSymptom {
  stutter,
  washedOut,
  noAudio,
  subtitleRendering;

  static PlaybackSymptom? fromString(String? value) {
    return switch (value?.trim()) {
      'stutter' => PlaybackSymptom.stutter,
      'washedOut' => PlaybackSymptom.washedOut,
      'noAudio' => PlaybackSymptom.noAudio,
      'subtitleRendering' => PlaybackSymptom.subtitleRendering,
      _ => null,
    };
  }
}

enum PlaybackAdvisoryEvidence { confirmed, candidate, info }

enum PlaybackAdvisoryCategory {
  video,
  audio,
  subtitle;

  String get label => switch (this) {
    PlaybackAdvisoryCategory.video => '视频',
    PlaybackAdvisoryCategory.audio => '音频',
    PlaybackAdvisoryCategory.subtitle => '字幕',
  };
}

class PlaybackSymptomAssessment {
  const PlaybackSymptomAssessment({
    required this.symptom,
    required this.supportedByProfile,
    required this.summary,
    required this.recommendation,
  });

  final PlaybackSymptom symptom;
  final bool supportedByProfile;
  final String summary;
  final String recommendation;

  Map<String, dynamic> toJson() => {
    'symptom': symptom.name,
    'supportedByProfile': supportedByProfile,
    'summary': summary,
    'recommendation': recommendation,
  };
}

class PlaybackAdvisory {
  const PlaybackAdvisory({
    required this.code,
    required this.category,
    required this.evidence,
    required this.title,
    required this.detail,
    required this.recommendation,
  });

  final String code;
  final PlaybackAdvisoryCategory category;
  final PlaybackAdvisoryEvidence evidence;
  final String title;
  final String detail;
  final String recommendation;

  Map<String, dynamic> toJson() => {
    'code': code,
    'category': category.name,
    'categoryLabel': category.label,
    'evidence': evidence.name,
    'title': title,
    'detail': detail,
    'recommendation': recommendation,
  };
}

class PlaybackCompatibilityDiagnosis {
  const PlaybackCompatibilityDiagnosis({
    required this.target,
    required this.advisories,
    this.symptomAssessment,
  });

  final PlaybackTarget target;
  final List<PlaybackAdvisory> advisories;
  final PlaybackSymptomAssessment? symptomAssessment;

  int get attentionCount => advisories
      .where((item) => item.evidence == PlaybackAdvisoryEvidence.candidate)
      .length;

  String get status => attentionCount > 0 ? 'needs-attention' : 'verified';

  Map<String, dynamic> toJson() => {
    'target': target.name,
    'targetLabel': target.label,
    'status': status,
    'attentionCount': attentionCount,
    'advisories': advisories.map((item) => item.toJson()).toList(),
    if (symptomAssessment != null)
      'symptomAssessment': symptomAssessment!.toJson(),
  };
}

/// Converts an ffprobe-backed profile into conservative playback advisories.
///
/// Open Filmly uses VLC on the supported playback targets. These rules never
/// label a codec as categorically unsupported: VLC may fall back to software
/// decoding or downmixing. They only explain media properties that often need
/// a compatible display, audio route, font, or OCR step.
class PlaybackCompatibilityService {
  const PlaybackCompatibilityService();

  PlaybackCompatibilityDiagnosis analyze(
    MediaTechnicalProfile profile, {
    required PlaybackTarget target,
    String targetLanguage = 'zh-CN',
    PlaybackSymptom? symptom,
  }) {
    final advisories = <PlaybackAdvisory>[];
    final codec = profile.videoCodec?.trim().toLowerCase() ?? '';

    if (profile.isHdr) {
      advisories.add(
        PlaybackAdvisory(
          code: 'hdr-output-path',
          category: PlaybackAdvisoryCategory.video,
          evidence: PlaybackAdvisoryEvidence.candidate,
          title: 'HDR 输出链路需要确认',
          detail:
              'ffprobe 确认视频使用 ${_hdrLabel(profile.colorTransfer)}；'
              '${target.label}、显示器和输出链路共同决定亮度与色彩是否正确。',
          recommendation: '如果画面发灰、过暗或过亮，先检查系统 HDR 与显示器设置，再考虑色调映射。',
        ),
      );
    }

    final highResolution =
        (profile.width ?? 0) >= 3840 || (profile.height ?? 0) >= 2160;
    final demandingCodec = const {'hevc', 'h265', 'av1', 'vp9'}.contains(codec);
    if (highResolution && (demandingCodec || (profile.bitDepth ?? 8) >= 10)) {
      advisories.add(
        PlaybackAdvisory(
          code: 'high-decode-load',
          category: PlaybackAdvisoryCategory.video,
          evidence: PlaybackAdvisoryEvidence.candidate,
          title: '高解码负载',
          detail:
              '媒体为 ${profile.resolutionLabel} ${codec.isEmpty ? '视频' : codec.toUpperCase()}'
              '${profile.bitDepth == null ? '' : ' ${profile.bitDepth}bit'}；'
              '是否流畅取决于设备硬件解码和网络吞吐。',
          recommendation: '播放卡顿时先切换本地连接或有线网络，并检查设备是否启用硬件解码。',
        ),
      );
    }

    final surround = profile.audioTracks.where(
      (track) =>
          (track.channels ?? 0) >= 6 ||
          const {
            'truehd',
            'dts',
            'dts_hd',
            'dts-hd',
            'eac3',
          }.contains(track.codec.toLowerCase()),
    );
    if (surround.isNotEmpty) {
      final codecs = surround
          .map((track) => track.codec.toUpperCase())
          .where((value) => value.isNotEmpty)
          .toSet()
          .join('/');
      advisories.add(
        PlaybackAdvisory(
          code: 'surround-output',
          category: PlaybackAdvisoryCategory.audio,
          evidence: PlaybackAdvisoryEvidence.candidate,
          title: '多声道输出需要确认',
          detail:
              '检测到${codecs.isEmpty ? '多声道' : codecs}音轨；'
              '实际直通、解码或降混由 ${target.label} 的输出设备和 VLC 音频链路决定。',
          recommendation: '无声或声道异常时切换另一条音轨，并核对系统输出格式与接收设备。',
        ),
      );
    }

    final styledSubtitles = profile.subtitleTracks.where(
      (track) => const {'ass', 'ssa'}.contains(track.codec.toLowerCase()),
    );
    if (styledSubtitles.isNotEmpty) {
      final fontCount = profile.embeddedFontCount;
      advisories.add(
        PlaybackAdvisory(
          code: 'styled-subtitle-fonts',
          category: PlaybackAdvisoryCategory.subtitle,
          evidence: fontCount > 0
              ? PlaybackAdvisoryEvidence.info
              : PlaybackAdvisoryEvidence.candidate,
          title: fontCount > 0 ? '样式字幕带有字体附件' : '样式字幕缺少内嵌字体证据',
          detail: fontCount > 0
              ? '检测到 ASS/SSA 样式字幕和 $fontCount 个内嵌字体附件；'
                    '仍可能引用附件之外的系统字体。'
              : '检测到 ASS/SSA 样式字幕，但 ffprobe 没有发现内嵌字体附件。',
          recommendation: fontCount > 0
              ? '若仍有错位或缺字，再检查字幕实际引用的字体名称。'
              : '字幕错位、缺字或样式异常时，优先封装所需字体或安装对应字体。',
        ),
      );
    }

    final imageSubtitles = profile.subtitleTracks.where(
      (track) => _isImageSubtitle(track.codec),
    );
    if (imageSubtitles.isNotEmpty) {
      advisories.add(
        PlaybackAdvisory(
          code: 'image-subtitle-ocr',
          category: PlaybackAdvisoryCategory.subtitle,
          evidence: PlaybackAdvisoryEvidence.info,
          title: '图像字幕需要 OCR',
          detail:
              '检测到 PGS/VobSub/DVB 一类图像字幕；播放器可尝试显示，'
              '但全文搜索、翻译和内容纠错前需要 OCR。',
          recommendation: '需要搜索或翻译时，先转为 SRT/VTT，或运行本地 OCR/字幕生成任务。',
        ),
      );
    }

    final tracks = [...profile.audioTracks, ...profile.subtitleTracks];
    if (tracks.isNotEmpty &&
        tracks.any((track) => track.language.trim().isEmpty)) {
      advisories.add(
        const PlaybackAdvisory(
          code: 'missing-track-language',
          category: PlaybackAdvisoryCategory.subtitle,
          evidence: PlaybackAdvisoryEvidence.candidate,
          title: '轨道语言标签不完整',
          detail: '至少一条音轨或字幕轨道没有语言标签，自动选轨可能选错。',
          recommendation: '先在播放器中确认正确轨道；整理时为轨道补充标准语言标签。',
        ),
      );
    }

    if (_wantsChinese(targetLanguage) &&
        profile.subtitleTracks.isNotEmpty &&
        !profile.subtitleTracks.any(_looksChinese)) {
      advisories.add(
        const PlaybackAdvisory(
          code: 'preferred-subtitle-not-confirmed',
          category: PlaybackAdvisoryCategory.subtitle,
          evidence: PlaybackAdvisoryEvidence.candidate,
          title: '未确认中文字幕',
          detail: '内嵌字幕的语言或标题中没有可确认的中文标记。',
          recommendation: '检查同目录字幕旁车；仍没有时再生成或翻译中文字幕。',
        ),
      );
    }

    return PlaybackCompatibilityDiagnosis(
      target: target,
      advisories: List.unmodifiable(advisories),
      symptomAssessment: symptom == null
          ? null
          : _assessSymptom(symptom, profile, advisories),
    );
  }

  PlaybackSymptomAssessment _assessSymptom(
    PlaybackSymptom symptom,
    MediaTechnicalProfile profile,
    List<PlaybackAdvisory> advisories,
  ) {
    bool has(String code) => advisories.any((item) => item.code == code);
    return switch (symptom) {
      PlaybackSymptom.stutter =>
        has('high-decode-load')
            ? const PlaybackSymptomAssessment(
                symptom: PlaybackSymptom.stutter,
                supportedByProfile: true,
                summary: '技术画像存在高解码负载，可能与卡顿相关，但仍需同时检查来源吞吐。',
                recommendation: '先确认硬件解码，再比较本地播放与 SMB/WebDAV 播放是否同样卡顿。',
              )
            : PlaybackSymptomAssessment(
                symptom: PlaybackSymptom.stutter,
                supportedByProfile: false,
              summary:
                  '当前 ${profile.resolutionLabel} 技术画像没有发现明确的 4K/高位深解码负载证据；'
                  '仅凭 ffprobe 不能把卡顿归因于编码。',
              recommendation: '比较本地与网络来源，并查看播放时的缓冲、磁盘和硬件解码状态。',
            ),
      PlaybackSymptom.washedOut =>
        has('hdr-output-path')
            ? const PlaybackSymptomAssessment(
                symptom: PlaybackSymptom.washedOut,
                supportedByProfile: true,
                summary: '视频带 HDR/PQ/HLG 信号，输出链路可能与发灰、过暗或过亮有关。',
                recommendation: '先核对系统 HDR、显示器模式和色调映射，再判断文件是否异常。',
              )
            : const PlaybackSymptomAssessment(
                symptom: PlaybackSymptom.washedOut,
                supportedByProfile: false,
                summary: 'ffprobe 没有确认 HDR 传输特征，暂不能把颜色异常归因于 HDR。',
                recommendation: '检查播放器色彩设置、显示器配置，并与其他播放器做同一时间点对比。',
              ),
      PlaybackSymptom.noAudio =>
        has('surround-output')
            ? const PlaybackSymptomAssessment(
                symptom: PlaybackSymptom.noAudio,
                supportedByProfile: true,
                summary: '文件含多声道或影院音频轨道，输出设备、直通或降混设置可能导致无声。',
                recommendation: '先切换另一条音轨，再核对系统输出格式和接收设备。',
              )
            : PlaybackSymptomAssessment(
                symptom: PlaybackSymptom.noAudio,
                supportedByProfile: false,
                summary:
                    'ffprobe 检测到 ${profile.audioTracks.length} 条音轨，但没有发现明确的多声道输出风险。',
                recommendation: '检查当前选中音轨、静音和音量，再重试播放。',
              ),
      PlaybackSymptom.subtitleRendering =>
        has('styled-subtitle-fonts') || has('image-subtitle-ocr')
            ? const PlaybackSymptomAssessment(
                symptom: PlaybackSymptom.subtitleRendering,
                supportedByProfile: true,
                summary: '字幕格式包含样式字体或图像字幕特征，可能与错位、缺字或无法编辑有关。',
                recommendation: '先确认字幕轨道格式，再检查字体附件，或切换到 SRT/VTT 文本字幕。',
              )
            : const PlaybackSymptomAssessment(
                symptom: PlaybackSymptom.subtitleRendering,
                supportedByProfile: false,
                summary: '当前内嵌字幕画像没有发现 ASS/SSA 或图像字幕特征。',
                recommendation: '继续检查外部字幕文件编码、时间轴和当前选中的轨道。',
              ),
    };
  }

  bool _isImageSubtitle(String codec) {
    final value = codec.toLowerCase();
    return value.contains('pgs') ||
        value == 'dvd_subtitle' ||
        value == 'dvb_subtitle' ||
        value == 'xsub';
  }

  bool _wantsChinese(String language) {
    final value = language.toLowerCase();
    return value.startsWith('zh') ||
        value.contains('chinese') ||
        value == 'zho' ||
        value == 'chi';
  }

  bool _looksChinese(MediaTechnicalTrack track) {
    final value = '${track.language} ${track.title}'.toLowerCase().replaceAll(
      RegExp(r'[\s_.-]+'),
      '',
    );
    return const [
      'zh',
      'zho',
      'chi',
      'chs',
      'cht',
      'hans',
      'hant',
      '中文',
      '简体',
      '繁体',
    ].any(value.contains);
  }

  String _hdrLabel(String? transfer) {
    return switch (transfer?.toLowerCase()) {
      'smpte2084' => 'HDR10/PQ',
      'arib-std-b67' => 'HLG',
      _ => 'HDR',
    };
  }
}
