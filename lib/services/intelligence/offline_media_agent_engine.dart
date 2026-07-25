import '../../data/intelligence/agent_models.dart';
import '../../data/repositories/media_repository.dart';
import '../../data/repositories/playback_progress_repository.dart';
import 'agent_planner.dart';
import 'agent_tools.dart';
import 'conversational_agent_engine.dart';
import 'library_intelligence_indexer.dart';
import 'local_rule_agent_planner.dart';
import 'media_agent_service.dart';
import 'media_probe_service.dart';
import 'semantic_search_service.dart';

/// Runs grounded Media Agent turns without Gemini: local rule planner + tools
/// + optional safe plan creation. Returns null when the request is outside the
/// offline allowlist (caller may escalate to a cloud engine).
class OfflineMediaAgentEngine {
  OfflineMediaAgentEngine({
    required this.mediaRepository,
    required this.progressRepository,
    required this.agentService,
    this.semanticSearch,
    this.intelligenceIndexer,
    this.mediaProbeService,
    this.planner = const LocalRuleAgentPlanner(),
  });

  final MediaRepository mediaRepository;
  final PlaybackProgressRepository progressRepository;
  final MediaAgentService agentService;
  final SemanticSearchService? semanticSearch;
  final LibraryIntelligenceIndexer? intelligenceIndexer;
  final MediaProbeService? mediaProbeService;
  final LocalRuleAgentPlanner planner;

  Future<ConversationalTurnResult?> tryHandle(String userPrompt) async {
    final prompt = userPrompt.trim();
    if (prompt.isEmpty) return null;

    final toolIntent = planner.tryToolIntent(prompt);
    if (toolIntent != null) {
      final payload = await AgentTools.execute(
        name: toolIntent.tool,
        arguments: toolIntent.arguments,
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        semanticSearch: semanticSearch,
        intelligenceIndexer: intelligenceIndexer,
        mediaProbeService: mediaProbeService,
      );
      return ConversationalTurnResult(
        replyText: _formatToolReply(toolIntent.tool, payload),
        toolsUsed: [toolIntent.tool],
        resultItems: AgentTools.resultItemsFor(
          name: toolIntent.tool,
          payload: payload,
        ),
      );
    }

    final planIntent = planner.tryMatch(prompt);
    if (planIntent == null) return null;

    late final MediaAgentPlan plan;
    try {
      plan = await agentService.plan(
        planIntent.operation,
        query: planIntent.query,
        collectionName: planIntent.collectionName,
      );
    } on AgentPlannerException {
      rethrow;
    } on StateError catch (error) {
      throw AgentPlannerException('本地计划生成失败：${error.message}');
    } catch (_) {
      throw const AgentPlannerException('本地计划生成失败，且没有修改媒体库或文件。');
    }
    final previewLines = plan.preview
        .take(8)
        .map(
          (item) =>
              '· ${item.title}${item.detail.isEmpty ? '' : ' — ${item.detail}'}',
        )
        .join('\n');
    final reply = StringBuffer()
      ..writeln('已根据本地规则生成可审核计划：**${plan.title}**')
      ..writeln(plan.description)
      ..writeln('影响范围 ${plan.preview.length} 项（预览最多 8 条）：')
      ..writeln(previewLines.isEmpty ? '· （无匹配项）' : previewLines)
      ..writeln();
    if (planIntent.operation == MediaAgentOperation.namingDryRun) {
      reply
        ..writeln('下一步：在计划详情中可「排除」单条 →「复核指纹并确认」→「验证 dry-run 日志」。')
        ..writeln('当前不会改名、移动文件或重写旁车。');
    } else {
      reply.writeln('下一步：在计划卡片中「审核并确认」后才会执行；不会静默改动媒体文件。');
    }
    return ConversationalTurnResult(
      replyText: reply.toString(),
      plan: plan,
      toolsUsed: ['local_rule_plan:${planIntent.operation.name}'],
    );
  }

  String _formatToolReply(String tool, Map<String, dynamic> payload) {
    if (payload['error'] != null) {
      final hint = payload['hint']?.toString();
      return [
        '工具 `$tool` 未能完成：${payload['error']}',
        if (hint != null && hint.isNotEmpty) hint,
      ].join('\n');
    }

    switch (tool) {
      case 'get_library_stats':
        return '本地影视库统计（真实库数据）：\n'
            '· 总计 ${payload['totalCount']} 项\n'
            '· 电影 ${payload['movieCount']} · 剧集 ${payload['tvCount']}\n'
            '· 收藏 ${payload['favoriteCount']}\n'
            '· 有播放记录 ${payload['watchedCount'] ?? '—'} · 未观看估算 ${payload['unwatchedCount'] ?? '—'}';
      case 'get_continue_watching':
        final items = payload['items'];
        final count = payload['count'] ?? 0;
        if (items is! List || items.isEmpty) {
          return '目前没有可继续播放的内容。';
        }
        return '找到 $count 部尚未看完的内容，已按最近观看排序。点击下方条目即可从上次位置继续。';
      case 'get_recently_added':
        final count = payload['count'] ?? 0;
        return '最近加入媒体库的内容共 $count 部，点击下方条目可查看详情。';
      case 'inspect_library_health':
        final categories = payload['categoryCounts'];
        int count(String key) {
          if (categories is! Map) return 0;
          final value = categories[key];
          if (value is int) return value;
          if (value is num) return value.toInt();
          return int.tryParse(value?.toString() ?? '') ?? 0;
        }

        return 'Library Doctor 已只读检查 ${payload['totalChecked'] ?? 0} 项：\n'
            '· 确定问题 ${payload['confirmedIssueCount'] ?? 0}\n'
            '· 待确认候选 ${payload['candidateCount'] ?? 0}\n'
            '· 暂时无法检查 ${payload['unavailableCheckCount'] ?? 0}\n'
            '· 元数据 ${count('metadata')} · 重复 ${count('duplicates')} · '
            '字幕 ${count('subtitles')} · 画质 ${count('quality')}\n'
            '· 已匹配影视 ${payload['matchedMetadataCount'] ?? 0} · '
            '疑似影视但未匹配 ${payload['unmatchedLikelyMediaCount'] ?? 0} · '
            '未分类普通视频 ${payload['unclassifiedMediaCount'] ?? 0}（不计为元数据故障）\n'
            '下方按问题类型列出可点击样例。本次检查不会修改媒体库或文件。';
      case 'inspect_metadata_health':
        final samples = payload['samples'];
        final sampleText = samples is List && samples.isNotEmpty
            ? '\n样例：${samples.take(5).map((s) => s is Map ? s['title'] : s).join('、')}'
            : '';
        return '元数据健康度：\n'
            '· 检查 ${payload['totalChecked']} 项\n'
            '· 缺海报 ${payload['missingPosterCount']}\n'
            '· 缺评分 ${payload['missingRatingCount']}\n'
            '· 缺简介 ${payload['missingOverviewCount'] ?? 0}'
            '$sampleText';
      case 'inspect_media_issues':
        if (payload['issueType'] == 'missingPreferredTextSubtitles') {
          return '目标语言文本字幕就绪度（${payload['targetLanguage']}）：只读检查 '
              '${payload['checkedCount']} 项。\n'
              '· 已可用于搜索 ${payload['readyCount']}\n'
              '· 只有强制字幕 ${payload['forcedOnlyCount'] ?? 0}\n'
              '· 只有图像字幕 ${payload['imageOnlyCount']}\n'
              '· 文本字幕语言待确认 ${payload['languageUnverifiedCount']}\n'
              '· 确认缺少 ${payload['missingCount']}\n'
              '· 暂时无法判断 ${payload['unavailableCount']}\n'
              '下方只列出尚未就绪的条目；本次不会生成字幕、执行 OCR 或改动文件。';
        }
        if (payload['issueType'] == 'duplicates' &&
            payload['deepVerification'] == true) {
          return '重复项深度核验：发现 ${payload['foundCount']} 组，涉及 '
              '${payload['affectedFileCount']} 个文件。\n'
              '· ffprobe 尝试 ${payload['probeAttemptedCount']} 项，成功 '
              '${payload['probeSucceededCount']} 项\n'
              '· 已具备直接证据或完整技术画像 ${payload['classifiedGroupCount']} 组\n'
              '· 仍需后续核验 ${payload['unclassifiedGroupCount']} 组\n'
              '本次只读取媒体信息，不会删除或移动文件。';
        }
        return '问题检查（${payload['issueType']}）：发现 ${payload['foundCount']} 项'
            '。下方条目可逐项查看。\n'
            '说明：本次只生成报告，不会删除或移动文件。';
      case 'search_media':
        final media = payload['media'];
        final list = media is List
            ? media
                  .take(12)
                  .map((item) {
                    if (item is! Map) return '· $item';
                    final year = item['year']?.toString() ?? '';
                    final watched = item['hasWatched'] == true ? '已看' : '未看';
                    return '· ${item['title']}${year.isEmpty ? '' : ' ($year)'} · $watched';
                  })
                  .join('\n')
            : '';
        return '检索到 ${payload['count']} 部相关作品：\n${list.isEmpty ? '· 无匹配' : list}';
      case 'search_dialogue_scenes':
        final scenes = payload['scenes'];
        if (scenes is! List || scenes.isEmpty) {
          return '对白/场景检索无结果。若刚导入字幕，请先在 Media Intelligence 中建立索引。';
        }
        final list = scenes
            .take(10)
            .map((item) {
              if (item is! Map) return '· $item';
              final start = item['startMs'];
              final time = start is int
                  ? _formatMs(start)
                  : (int.tryParse(start?.toString() ?? '') != null
                        ? _formatMs(int.parse(start.toString()))
                        : '—');
              return '· ${item['title']} @ $time — ${item['snippet'] ?? item['reason'] ?? ''}';
            })
            .join('\n');
        return '场景/对白匹配 ${payload['count']} 条：\n$list';
      case 'get_intelligence_status':
        return 'Media Intelligence 状态：\n'
            '· 库条目 ${payload['libraryItems']}\n'
            '· 智能资产 ${payload['intelligenceAssets']}\n'
            '· 已关联媒体 ${payload['linkedAssets']}\n'
            '· 有字幕/对白索引 ${payload['assetsWithTranscripts']}\n'
            '${payload['hint'] ?? '无对白结果时请先 Index library 或放入 .srt 旁车。'}';
      case 'inspect_naming_issues':
        final found = payload['foundCount'] ?? 0;
        final needs = payload['needsRenameCount'] ?? 0;
        final blocked = payload['blockedCount'] ?? 0;
        final collisions = payload['collisionRiskCount'] ?? 0;
        if (found == 0) {
          return '命名检查完成（只读 dry-run）：在 ${payload['checkedCount'] ?? 0} 项中'
              '未发现需要改名或被拦截的文件名。不会修改任何文件。';
        }
        return '命名检查完成（只读 dry-run，检查 ${payload['checkedCount'] ?? 0} 项）：\n'
            '· 需要改名 $needs\n'
            '· 因身份不足被拦截 $blocked\n'
            '· 目标名冲突风险 $collisions\n'
            '下方列出当前名→建议名；本次不会改名、移动文件或重写旁车。';
      case 'inspect_media_technical':
        final items = payload['items'];
        if (items is! List || items.isEmpty) {
          return payload['hint']?.toString() ?? '没有找到可检测的媒体。';
        }
        final verified = items
            .where((item) => item is Map && item['status'] == 'succeeded')
            .length;
        final attention = items.fold<int>(0, (total, item) {
          if (item is! Map || item['playbackDiagnosis'] is! Map) return total;
          final diagnosis = item['playbackDiagnosis'] as Map;
          final count = diagnosis['attentionCount'];
          return total +
              (count is num ? count.toInt() : int.tryParse('$count') ?? 0);
        });
        Map? symptomAssessment;
        for (final item in items) {
          if (item is! Map || item['playbackDiagnosis'] is! Map) continue;
          final diagnosis = item['playbackDiagnosis'] as Map;
          if (diagnosis['symptomAssessment'] is Map) {
            symptomAssessment = diagnosis['symptomAssessment'] as Map;
            break;
          }
        }
        final symptomText = symptomAssessment == null
            ? ''
            : '\n症状判断：${symptomAssessment['summary']}\n'
                  '下一步：${symptomAssessment['recommendation']}';
        return '已用 ffprobe 只读检测 ${items.length} 项，其中 $verified 项获得真实技术画像。'
            '${attention > 0 ? '发现 $attention 条需要结合设备确认的播放提示。' : ''}'
            '下方可查看分辨率、编码、音轨、内嵌字幕和兼容性摘要。'
            '$symptomText';
      case 'analyze_viewing_habits':
        final genres = payload['topGenres'];
        final genreText = genres is List ? genres.join('、') : '—';
        return '观看习惯（基于本地进度与类型标签）：\n'
            '· 库内 ${payload['totalMedia']} · 有进度 ${payload['watchedMedia']}\n'
            '· 常见类型：$genreText';
      default:
        return '工具 `$tool` 结果：${payload.toString()}';
    }
  }

  String _formatMs(int ms) {
    final d = Duration(milliseconds: ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))}';
  }
}
