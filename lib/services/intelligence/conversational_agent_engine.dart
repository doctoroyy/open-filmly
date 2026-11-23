import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../data/intelligence/agent_models.dart';
import '../../data/repositories/media_repository.dart';
import '../../data/repositories/playback_progress_repository.dart';
import '../llm/gemini_llm_client.dart';
import '../llm/llm_client.dart';
import '../llm/llm_types.dart';
import 'agent_planner.dart';
import 'agent_tools.dart';
import 'library_intelligence_indexer.dart';
import 'media_agent_service.dart';
import 'media_probe_service.dart';
import 'semantic_search_service.dart';

class ConversationalTurnResult {
  const ConversationalTurnResult({
    required this.replyText,
    this.plan,
    this.toolsUsed = const [],
    this.resultItems = const [],
  });

  final String replyText;
  final MediaAgentPlan? plan;
  final List<String> toolsUsed;
  final List<AgentResultItem> resultItems;
}

class ConversationalAgentEngine {
  ConversationalAgentEngine({
    this.llmClient,
    this.apiKey = '',
    required this.mediaRepository,
    required this.progressRepository,
    required this.agentService,
    this.semanticSearch,
    this.intelligenceIndexer,
    this.mediaProbeService,
    this.model = 'gemini-2.5-flash',
    this.client,
  });

  final LlmClient? llmClient;
  final String apiKey;
  final MediaRepository mediaRepository;
  final PlaybackProgressRepository progressRepository;
  final MediaAgentService agentService;
  final SemanticSearchService? semanticSearch;
  final LibraryIntelligenceIndexer? intelligenceIndexer;
  final MediaProbeService? mediaProbeService;
  final String model;
  final http.Client? client;

  /// 为调用方提供的会话上下文执行单轮对话与多轮工具调度。
  Future<ConversationalTurnResult> sendUserMessage({
    required String userPrompt,
    List<AgentModelContextMessage> context = const [],
  }) async {
    final input = userPrompt.trim();
    if (input.isEmpty) {
      throw const AgentPlannerException('请输入有效的对话内容');
    }
    if (llmClient == null && apiKey.trim().isEmpty) {
      throw const AgentPlannerException('尚未配置 AI 模型服务');
    }

    final messages = <LlmMessage>[
      const LlmMessage(role: LlmRole.system, text: _systemPrompt),
      for (final message in context)
        if (message.content.trim().isNotEmpty)
          LlmMessage(
            role: message.role == AgentConversationRole.model
                ? LlmRole.assistant
                : LlmRole.user,
            text: message.content.trim(),
          ),
      LlmMessage(role: LlmRole.user, text: input),
    ];

    final ownsClient = llmClient == null && client == null;
    final requestClient = ownsClient ? http.Client() : client;
    final effectiveClient =
        llmClient ??
        GeminiLlmClient(
          apiKey: apiKey.trim(),
          model: model,
          httpClient: requestClient!,
          requestTimeout: const Duration(seconds: 45),
        );

    final toolSpecs = AgentTools.declarations
        .map(
          (decl) => LlmToolSpec(
            name: decl['name']?.toString() ?? '',
            description: decl['description']?.toString() ?? '',
            parameters: LlmHttpSupport.asStringDynamicMap(decl['parameters']),
          ),
        )
        .toList(growable: false);

    final toolsUsed = <String>[];
    final resultItems = <AgentResultItem>[];
    MediaAgentPlan? generatedPlan;
    String finalReply = '';

    try {
      var loopCount = 0;
      while (loopCount < 5) {
        loopCount++;

        final response = await effectiveClient.complete(
          LlmRequest(
            messages: List.unmodifiable(messages),
            tools: toolSpecs,
            temperature: 0.2,
            maxOutputTokens: 1024,
          ),
        );

        if (response.toolCalls.isNotEmpty) {
          messages.add(
            LlmMessage(
              role: LlmRole.assistant,
              text: response.text,
              toolCalls: response.toolCalls,
            ),
          );

          for (final call in response.toolCalls) {
            final toolName = call.name;
            final toolArgs = call.arguments;
            toolsUsed.add(toolName);

            final toolResult = await AgentTools.execute(
              name: toolName,
              arguments: toolArgs,
              mediaRepository: mediaRepository,
              progressRepository: progressRepository,
              semanticSearch: semanticSearch,
              intelligenceIndexer: intelligenceIndexer,
              mediaProbeService: mediaProbeService,
            );
            resultItems.addAll(
              AgentTools.resultItemsFor(name: toolName, payload: toolResult),
            );
            final providerToolResult = AgentTools.providerPayloadFor(toolResult);

            if (toolName == 'create_smart_collection') {
              generatedPlan = await agentService.plan(
                MediaAgentOperation.smartCollection,
                query: toolArgs['query']?.toString() ?? '',
                collectionName: toolArgs['collectionName']?.toString(),
              );
            } else if (toolName == 'batch_generate_subtitles') {
              generatedPlan = await agentService.plan(
                MediaAgentOperation.batchSubtitles,
                query: toolArgs['filterQuery']?.toString() ?? '',
              );
            } else if (toolName == 'rebuild_intelligence_index') {
              generatedPlan = await agentService.plan(
                MediaAgentOperation.rebuildIntelligenceIndex,
                query: toolArgs['filterQuery']?.toString() ?? '',
              );
            } else if (toolName == 'rematch_metadata') {
              generatedPlan = await agentService.plan(
                MediaAgentOperation.rematchMetadata,
                query: toolArgs['searchQuery']?.toString() ?? '',
              );
            }

            messages.add(
              LlmMessage(
                role: LlmRole.tool,
                toolCallId: call.id,
                toolName: toolName,
                text: jsonEncode(providerToolResult),
              ),
            );
          }
          continue;
        }

        finalReply = response.text.trim();
        break;
      }

      if (generatedPlan == null && _isPlanSuggested(input)) {
        try {
          generatedPlan = await agentService.planFromRequest(input);
        } catch (_) {}
      }

      return ConversationalTurnResult(
        replyText: finalReply.isEmpty
            ? (generatedPlan != null ? '已为你生成对应操作计划。' : '好的，处理完成。')
            : finalReply,
        plan: generatedPlan,
        toolsUsed: toolsUsed,
        resultItems: resultItems,
      );
    } on LlmException catch (error) {
      throw AgentPlannerException('Agent 思考失败：${error.message}');
    } catch (error) {
      throw AgentPlannerException(
        'Agent 思考失败：${LlmHttpSupport.sanitizeErrorText('$error', apiKey: apiKey)}',
      );
    } finally {
      if (ownsClient) requestClient?.close();
    }
  }

  static const String _systemPrompt = '''
你是 Open Filmly 的高级影视库 AI Copilot。你拥有影视库的多维度工具可供调阅。

指导原则：
1. 始终亲切、专业地解答用户问题。
2. 尽可能利用工具（如 search_media, get_library_stats, analyze_viewing_habits 等）获取真实影视数据后再做推演和推荐。
3. 如果用户的请求涉及生成计划（如“建合集”、“批量生成字幕”、“筛选低画质文件”等），在回复中清晰说明，并选出对应的操作。
4. 对影片、问题项、继续观看或场景结果，保持回答简洁；应用会把工具结果渲染成可点击列表，不要在正文重复抄写长清单。
5. 涉及删除、移动、重命名或批量改动时只能提出可审核计划，绝不声称已经静默执行。
''';

  bool _isPlanSuggested(String input) {
    final lower = input.toLowerCase();
    return lower.contains('合集') ||
        lower.contains('字幕') ||
        lower.contains('索引') ||
        lower.contains('reindex') ||
        lower.contains('重新匹配') ||
        lower.contains('元数据') ||
        lower.contains('重复') ||
        lower.contains('低画质') ||
        lower.contains('未看');
  }
}
