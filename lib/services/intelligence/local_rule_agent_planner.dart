import '../../data/intelligence/agent_models.dart';
import 'agent_planner.dart';

/// Offline, deterministic planner for common Chinese/English library tasks.
/// Used when Gemini is unavailable so Media Agent remains useful on a real
/// private library without a cloud key.
class LocalRuleAgentPlanner implements MediaAgentPlanner {
  const LocalRuleAgentPlanner();

  @override
  Future<AgentIntent> plan(String request) async {
    final intent = tryMatch(request);
    if (intent == null) {
      throw const AgentPlannerException(
        '无法在离线规则中识别该请求。可配置 Gemini API Key 处理更自由的自然语言，或换一种说法：影视库健康度 / 查重复 / 低画质 / 未观看 / 智能合集 / 生成字幕 / 修正元数据 / 修复 AI 索引',
      );
    }
    return intent;
  }

  /// Returns null when the request should be handled as a pure tool answer
  /// (stats/search) or is not recognized as a plan operation.
  AgentIntent? tryMatch(String request) {
    final text = request.trim();
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();

    // Destructive intent → never map to mutation; report only.
    if (RegExp(r'删除|移除|清空|rm\b|delete|remove\s+files?').hasMatch(lower)) {
      if (RegExp(r'重复|duplicate').hasMatch(lower)) {
        return const AgentIntent(
          operation: MediaAgentOperation.findDuplicates,
          reasoning: '拒绝静默删除；仅生成重复报告',
        );
      }
      return const AgentIntent(
        operation: MediaAgentOperation.libraryReport,
        reasoning: '拒绝破坏性请求；改为库统计报告',
      );
    }

    if (RegExp(r'字幕|subtitle|asr|whisper').hasMatch(lower) &&
        RegExp(r'生成|批量|补|generate|batch').hasMatch(lower)) {
      final query = _extractQuery(
        text,
        strip: RegExp(
          r'字幕的(?:片子|影片|电影)|给|只有|没有|缺少|片子|影片|电影|'
          r'可搜索(?:的)?|中文|'
          r'pgs|图像字幕|文本字幕|字幕|生成|批量|补全|补|一下|'
          r'generate|batch|searchable|chinese|image[- ]based|text|'
          r'subtitles?|for',
          caseSensitive: false,
        ),
      );
      return AgentIntent(
        operation: MediaAgentOperation.batchSubtitles,
        query: query,
        reasoning: 'offline:batchSubtitles',
      );
    }

    if (RegExp(
      r'重新匹配|修正.*匹配|重新刮削|重新识别|修复.*元数据|'
      r'metadata\s*(?:re)?match|rematch|rescrape',
    ).hasMatch(lower)) {
      final query = _extractQuery(
        text,
        strip: RegExp(
          r'重新匹配|修正|匹配|重新刮削|刮削|重新识别|识别|修复|'
          r'元数据|metadata|rematch|rescrape|帮我|一下|的',
          caseSensitive: false,
        ),
      );
      return AgentIntent(
        operation: MediaAgentOperation.rematchMetadata,
        query: query,
        reasoning: 'offline:rematchMetadata',
      );
    }

    if (RegExp(r'索引|index').hasMatch(lower) &&
        RegExp(r'重建|修复|重新建立|重新生成|rebuild|reindex|repair').hasMatch(lower)) {
      final query = _extractQuery(
        text,
        strip: RegExp(
          r'ai|media intelligence|智能|索引|index|重建|修复|重新建立|重新生成|rebuild|reindex|repair|帮我|一下|的',
          caseSensitive: false,
        ),
      );
      return AgentIntent(
        operation: MediaAgentOperation.rebuildIntelligenceIndex,
        query: query,
        reasoning: 'offline:rebuildIntelligenceIndex',
      );
    }

    if (RegExp(r'重复|duplicate').hasMatch(lower)) {
      return const AgentIntent(
        operation: MediaAgentOperation.findDuplicates,
        reasoning: 'offline:findDuplicates',
      );
    }

    if (RegExp(r'低画质|低分辨率|480p|360p|720p|sd\b|low\s*quality').hasMatch(lower)) {
      return const AgentIntent(
        operation: MediaAgentOperation.inspectLowQuality,
        reasoning: 'offline:inspectLowQuality',
      );
    }

    if (RegExp(r'未观看|没看过|长期未看|unwatched|never\s*watched').hasMatch(lower) &&
        !RegExp(r'合集|collection').hasMatch(lower)) {
      return const AgentIntent(
        operation: MediaAgentOperation.listUnwatched,
        reasoning: 'offline:listUnwatched',
      );
    }

    if (RegExp(r'智能合集|合集|collection|playlist').hasMatch(lower) ||
        RegExp(r'建一个|创建.*片|今晚看|推荐.*片').hasMatch(lower)) {
      final nameMatch = RegExp(r'[「"“](.+?)[」"”]').firstMatch(text);
      final collectionName = nameMatch?.group(1)?.trim();
      final query = _extractQuery(
        text,
        strip: RegExp(r'智能合集|合集|collection|playlist|建一个|创建|帮我|生成|名叫|叫做|叫|一下|吧'),
      );
      return AgentIntent(
        operation: MediaAgentOperation.smartCollection,
        query: query.isEmpty ? text : query,
        collectionName: collectionName,
        reasoning: 'offline:smartCollection',
      );
    }

    if (RegExp(r'健康度|库统计|全盘|overview|library\s*report|有多少').hasMatch(lower) &&
        !RegExp(r'缺字幕|无字幕|对白|场景').hasMatch(lower)) {
      return const AgentIntent(
        operation: MediaAgentOperation.libraryReport,
        reasoning: 'offline:libraryReport',
      );
    }

    // Naming *plan* (exclude/confirm/journal). Pure checks stay as tools.
    if (RegExp(r'命名|文件名|rename|filename').hasMatch(lower) &&
        RegExp(
          r'计划|整理|规范|批量|dry.?run|审核|确认',
          caseSensitive: false,
        ).hasMatch(lower)) {
      final query = _extractQuery(
        text,
        strip: RegExp(
          r'命名|文件名|改名|重命名|规范|计划|整理|批量|审核|确认|一下|帮我|'
          r'naming|rename|filename|plan|dry.?run|for|the|a|an',
          caseSensitive: false,
        ),
      );
      return AgentIntent(
        operation: MediaAgentOperation.namingDryRun,
        query: query,
        reasoning: 'offline:namingDryRun',
      );
    }

    return null;
  }

  /// Tool-oriented intents that answer immediately without a plan card.
  LocalToolIntent? tryToolIntent(String request) {
    final text = request.trim();
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();

    // Requests that explicitly ask to generate subtitle artifacts must enter
    // the reviewable plan lifecycle, not be mistaken for a read-only search.
    if (RegExp(r'字幕|subtitles?|asr|whisper').hasMatch(lower) &&
        RegExp(r'生成|批量|补|generate|batch|create').hasMatch(lower)) {
      return null;
    }

    if (RegExp(
      r'继续看|接着看|从上次|上次看到|继续播放|continue\s*watching|resume',
    ).hasMatch(lower)) {
      return const LocalToolIntent(
        tool: 'get_continue_watching',
        arguments: {},
      );
    }

    if (RegExp(r'最近加入|最近添加|刚加入|新入库|recently\s*added|latest').hasMatch(lower)) {
      return const LocalToolIntent(tool: 'get_recently_added', arguments: {});
    }

    if (RegExp(
          r'可搜索.*字幕|文本字幕|只有\s*(?:pgs|图像字幕)|'
          r'(?:pgs|vobsub).*(?:字幕|subtitle)|'
          r'searchable.*subtitles?|image[- ](?:based[- ]?)?subtitles?',
        ).hasMatch(lower) &&
        !RegExp(r'生成|批量|补|generate|batch|create').hasMatch(lower)) {
      final extracted = _extractQuery(
        text,
        strip: RegExp(
          r'检查|分析|看看|诊断|帮我|一下|哪些|片子|影片|电影|'
          r'没有|缺少|只有|可搜索(?:的)?|中文字幕|文本字幕|图像字幕|字幕|'
          r'pgs|vobsub|inspect|check|analy[sz]e|show|please|which|movies?|'
          r'missing|only|searchable|chinese|english|japanese|korean|'
          r'image[- ](?:based[- ]?)?|text|subtitles?',
          caseSensitive: false,
        ),
      );
      return LocalToolIntent(
        tool: 'inspect_media_issues',
        arguments: {
          'issueType': 'missingPreferredTextSubtitles',
          'targetLanguage': _subtitleTargetLanguage(lower),
          if (extracted.isNotEmpty) 'searchQuery': extracted,
        },
      );
    }

    if (RegExp(r'索引|intelligence|为什么.*搜不到|字幕索引|ai\s*index').hasMatch(lower) &&
        !RegExp(r'重建|修复|重新建立|重新生成|rebuild|reindex|repair').hasMatch(lower)) {
      return const LocalToolIntent(
        tool: 'get_intelligence_status',
        arguments: {},
      );
    }

    if (RegExp(
          r'画质|分辨率|编码|解码|音轨|内嵌字幕|技术信息|'
          r'播放.*(?:卡|顿|发灰|过暗|过亮|无声|没声音)|'
          r'字幕.*(?:错位|缺字|样式|不显示|乱码)|'
          r'codec|resolution|audio\s*track|embedded\s*subtitle|ffprobe|'
          r'playback.*(?:stutter|lag)|washed\s*out|no\s*audio|'
          r'subtitle.*(?:font|style|missing\s*glyph)',
        ).hasMatch(lower) &&
        !RegExp(r'重复|duplicate').hasMatch(lower)) {
      final extracted = _extractQuery(
        text,
        strip: RegExp(
          r'检查|分析|看看|诊断|一下|帮我|和|还有|以及|画质|分辨率|编码|解码|'
          r'为什么|播放|卡顿|卡|发灰|过暗|过亮|无声|没声音|'
          r'字幕样式|字幕错位|字幕|错位|缺字|样式|不显示|乱码|'
          r'音轨|内嵌字幕|字幕轨道|技术信息|codec|resolution|'
          r'audio\s*tracks?|embedded\s*subtitles?|ffprobe|'
          r'inspect|check|analy[sz]e|show|please|why|playback|'
          r'stutter|lag|washed\s*out|no\s*audio|font|style|'
          r'missing\s*glyph|\band\b|[,，;；]+',
          caseSensitive: false,
        ),
      );
      final query = extracted.replaceFirst(RegExp(r'的$'), '').trim();
      if (query.isNotEmpty) {
        final symptom = _playbackSymptom(lower);
        return LocalToolIntent(
          tool: 'inspect_media_technical',
          arguments: {'query': query, 'symptom': ?symptom},
        );
      }
    }

    if (RegExp(r'缺字幕|无字幕|missing\s*subtitle').hasMatch(lower)) {
      return const LocalToolIntent(
        tool: 'inspect_media_issues',
        arguments: {'issueType': 'missingSubtitles'},
      );
    }

    if (RegExp(r'重复|duplicate').hasMatch(lower)) {
      final verifyWithProbe = RegExp(
        r'深度|确认|核验|验证|精确|deep|verify|ffprobe',
      ).hasMatch(lower);
      return LocalToolIntent(
        tool: 'inspect_media_issues',
        arguments: {
          'issueType': 'duplicates',
          if (verifyWithProbe) 'verifyWithProbe': true,
        },
      );
    }

    if (RegExp(r'低画质|低分辨率|480p|360p|720p|sd\b|low\s*quality').hasMatch(lower)) {
      return const LocalToolIntent(
        tool: 'inspect_media_issues',
        arguments: {'issueType': 'lowQuality'},
      );
    }

    if (RegExp(
      r'(检查|分析|看看|诊断|体检).*(媒体库|影视库)|'
      r'(媒体库|影视库).*(健康|问题|体检|检查)|'
      r'library\s*(doctor|health|check)|全库体检',
    ).hasMatch(lower)) {
      return const LocalToolIntent(
        tool: 'inspect_library_health',
        arguments: {},
      );
    }

    if (RegExp(r'缺海报|缺评分|缺简介|metadata\s*health').hasMatch(lower)) {
      return const LocalToolIntent(
        tool: 'inspect_metadata_health',
        arguments: {},
      );
    }

    // Read-only check. Requests that ask for a reviewable plan go to tryMatch.
    if (RegExp(
          r'命名|文件名|改名|重命名|规范名|Title\s*\(Year\)|S\d{2}E\d{2}|naming|'
          r'rename\s*dry|filename\s*check',
        ).hasMatch(lower) &&
        !RegExp(r'计划|整理|批量规范|审核后').hasMatch(lower)) {
      final term = _extractQuery(
        text,
        strip: RegExp(
          r'命名|文件名|改名|重命名|规范|检查|分析|看看|一下|帮我|建议|dry-?run|'
          r'naming|rename|filename|check|for|the|a|an',
        ),
      );
      return LocalToolIntent(
        tool: 'inspect_naming_issues',
        arguments: {
          if (term.isNotEmpty) 'searchQuery': term,
        },
      );
    }

    if (RegExp(r'统计|有多少|多少部|library\s*stats|overview').hasMatch(lower) &&
        !RegExp(r'合集|字幕').hasMatch(lower)) {
      return const LocalToolIntent(tool: 'get_library_stats', arguments: {});
    }

    if (RegExp(r'观看习惯|偏好|常看|viewing\s*habit').hasMatch(lower)) {
      return const LocalToolIntent(
        tool: 'analyze_viewing_habits',
        arguments: {},
      );
    }

    // Dialogue/scene search only when the user explicitly asks for dialogue,
    // lines, scenes, or timestamps — never hardcode demo title words (e.g. 雨夜)
    // or steal smart-collection / title-search intents.
    final wantsCollection = RegExp(
      r'智能合集|合集|collection|playlist|建一个|创建.*片',
    ).hasMatch(lower);
    if (!wantsCollection &&
        (RegExp(r'对白|台词|场景|哪一集|哪一段|dialogue|scene|timestamp').hasMatch(lower) ||
            (RegExp(r'找|搜索|search').hasMatch(lower) &&
                RegExp(r'说|讲|出现|片段').hasMatch(lower)))) {
      final query = _extractQuery(
        text,
        strip: RegExp(
          r'对白|台词|场景|片段|找|搜索|一下|帮我|search|dialogue|scene|for|的|是|哪一集|哪一段',
        ),
      );
      if (query.isEmpty) return null;
      return LocalToolIntent(
        tool: 'search_dialogue_scenes',
        arguments: {'query': query},
      );
    }

    if (RegExp(r'找|搜索|search|有没有|看.*片').hasMatch(lower) &&
        !RegExp(r'合集|字幕|重复|健康').hasMatch(lower)) {
      final genre = _matchGenre(lower);
      final unwatched = RegExp(r'未观看|没看|unwatched').hasMatch(lower);
      final term = _extractQuery(
        text,
        strip: RegExp(
          r'找|搜索|一下|帮我|有没有|想看|推荐|未观看|没看过|没看|电影|剧|片|search|for|a|an|the|unwatched|genre',
        ),
      );
      return LocalToolIntent(
        tool: 'search_media',
        arguments: {
          if (term.isNotEmpty) 'searchTerm': term,
          'genre': ?genre,
          if (unwatched) 'unwatchedOnly': true,
        },
      );
    }

    return null;
  }

  String? _playbackSymptom(String lower) {
    if (RegExp(r'卡|顿|stutter|lag').hasMatch(lower)) return 'stutter';
    if (RegExp(r'发灰|过暗|过亮|washed\s*out').hasMatch(lower)) {
      return 'washedOut';
    }
    if (RegExp(r'无声|没声音|no\s*audio').hasMatch(lower)) {
      return 'noAudio';
    }
    if (RegExp(
      r'字幕.*(?:错位|缺字|样式|不显示|乱码)|'
      r'subtitle.*(?:font|style|missing\s*glyph)',
    ).hasMatch(lower)) {
      return 'subtitleRendering';
    }
    return null;
  }

  String _subtitleTargetLanguage(String lower) {
    if (RegExp(r'英文|英语|english').hasMatch(lower)) return 'en';
    if (RegExp(r'日文|日语|japanese').hasMatch(lower)) return 'ja';
    if (RegExp(r'韩文|韩语|korean').hasMatch(lower)) return 'ko';
    return 'zh-CN';
  }

  String? _matchGenre(String lower) {
    const genres = <String, String>{
      '科幻': '科幻',
      '悬疑': '悬疑',
      '动作': '动作',
      '动画': '动画',
      '喜剧': '喜剧',
      '恐怖': '恐怖',
      '爱情': '爱情',
      '纪录片': '纪录',
      'scifi': 'Sci-Fi',
      'sci-fi': 'Sci-Fi',
      'comedy': 'Comedy',
      'horror': 'Horror',
      'action': 'Action',
      'drama': 'Drama',
    };
    for (final entry in genres.entries) {
      if (lower.contains(entry.key)) return entry.value;
    }
    return null;
  }

  String _extractQuery(String text, {required RegExp strip}) {
    return text.replaceAll(strip, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

class LocalToolIntent {
  const LocalToolIntent({required this.tool, required this.arguments});

  final String tool;
  final Map<String, dynamic> arguments;
}
