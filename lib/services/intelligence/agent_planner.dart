import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../data/intelligence/agent_models.dart';
import '../llm/gemini_llm_client.dart';
import '../llm/llm_client.dart';
import '../llm/llm_types.dart';
import 'local_rule_agent_planner.dart';

class AgentIntent {
  const AgentIntent({
    required this.operation,
    this.query = '',
    this.collectionName,
    this.reasoning = '',
  });

  final MediaAgentOperation operation;
  final String query;
  final String? collectionName;
  final String reasoning;
}

abstract interface class MediaAgentPlanner {
  Future<AgentIntent> plan(String request);
}

/// Prefer offline rules for common library jobs; escalate free-form NL to a
/// remote planner when configured.
class CompositeMediaAgentPlanner implements MediaAgentPlanner {
  CompositeMediaAgentPlanner({required this.local, this.remote});

  final LocalRuleAgentPlanner local;
  final MediaAgentPlanner? remote;

  @override
  Future<AgentIntent> plan(String request) async {
    final matched = local.tryMatch(request);
    if (matched != null) return matched;
    final cloud = remote;
    if (cloud != null) return cloud.plan(request);
    return local.plan(request);
  }
}

class AgentPlannerException implements Exception {
  const AgentPlannerException(this.message);

  final String message;

  @override
  String toString() => 'AgentPlannerException: $message';
}

/// 基于通用 [LlmClient] 的自然语言安全操作规划器。
/// 仅将自然语言请求转换为白名单内的结构化计划，绝不向模型暴露文件路径或静默执行写操作。
class LlmAgentPlanner implements MediaAgentPlanner {
  LlmAgentPlanner({required this.client});

  final LlmClient client;

  @override
  Future<AgentIntent> plan(String request) async {
    final normalized = request.trim();
    if (normalized.isEmpty) {
      throw const AgentPlannerException('请输入希望 Agent 执行的任务');
    }

    try {
      final response = await client.complete(
        LlmRequest(
          messages: [
            LlmMessage(role: LlmRole.user, text: _prompt(normalized)),
          ],
          temperature: 0,
          maxOutputTokens: 512,
          jsonMode: true,
          responseSchema: _responseSchema,
        ),
      );
      return _parseResponseText(response.text);
    } on AgentPlannerException {
      rethrow;
    } on LlmException catch (error) {
      throw AgentPlannerException(error.message);
    } catch (error) {
      throw AgentPlannerException(
        'Agent 规划失败：${LlmHttpSupport.sanitizeErrorText('$error')}',
      );
    }
  }

  AgentIntent _parseResponseText(String rawText) {
    try {
      if (rawText.trim().isEmpty) {
        throw const AgentPlannerException('模型没有返回 Agent 规划');
      }
      final jsonText = _stripJsonEnvelope(rawText);
      final value = jsonDecode(jsonText);
      if (value is! Map) {
        throw const AgentPlannerException('模型返回的规划不是 JSON 对象');
      }
      final operationName = value['operation']?.toString().trim() ?? '';
      final operation = MediaAgentOperation.values.firstWhere(
        (item) => item.name == operationName,
        orElse: () => throw AgentPlannerException(
          '模型返回了不允许的 Agent 操作：$operationName',
        ),
      );
      return AgentIntent(
        operation: operation,
        query: value['query']?.toString().trim() ?? '',
        collectionName: value['collectionName']?.toString().trim(),
        reasoning: value['reasoning']?.toString().trim() ?? '',
      );
    } on AgentPlannerException {
      rethrow;
    } catch (error) {
      throw AgentPlannerException('无法解析 Agent 规划：$error');
    }
  }

  String _stripJsonEnvelope(String value) {
    var result = value.trim();
    result = result
        .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
        .replaceFirst(RegExp(r'\s*```$'), '')
        .trim();
    final start = result.indexOf('{');
    final end = result.lastIndexOf('}');
    if (start >= 0 && end > start) {
      result = result.substring(start, end + 1);
    }
    return result;
  }

  static final Map<String, dynamic> _responseSchema = {
    'type': 'object',
    'properties': {
      'operation': {
        'type': 'string',
        'enum': [
          for (final value in MediaAgentOperation.values) value.name,
        ],
      },
      'query': {'type': 'string'},
      'collectionName': {'type': 'string'},
      'reasoning': {'type': 'string'},
    },
    'required': ['operation'],
    'propertyOrdering': [
      'operation',
      'query',
      'collectionName',
      'reasoning',
    ],
  };

  String _prompt(String request) =>
      '''
你是 Open Filmly 的私人影视库 Agent 规划器。你的工作只是把用户请求转换成一个安全的结构化计划，不执行任何操作。

用户请求：$request

只允许返回以下 operation 之一：
- batchSubtitles：批量生成字幕
- findDuplicates：查找重复媒体，只生成报告
- inspectLowQuality：检查低画质文件，只生成报告
- smartCollection：建立智能合集
- rematchMetadata：为用户明确点名的影片生成 TMDB 修正匹配计划
- rebuildIntelligenceIndex：修复缺失或不完整的本地 AI 索引
- listUnwatched：列出长期未观看内容
- customFilter：按照复合条件筛选报告
- libraryReport：影视库全盘统计与健康度分析
- namingDryRun：命名规范 dry-run 计划（Title (Year) / Show - SxxEyy），只审核不改名

规则：
1. 删除、移动、重命名、覆盖文件等请求不得映射到任何破坏性操作；请选择最接近的只读报告操作（命名请求用 namingDryRun），或返回 listUnwatched。
2. 如果用户要求合集，填写 query 和 collectionName。
3. 如果用户没有提供合集名称，collectionName 留空。
4. 只返回 JSON，不要 markdown，不要额外解释。
''';
}

/// 兼容既有测试与调用方的包装类：优先使用注入的 [LlmClient]，
/// 若仅传入旧版 `apiKey` 参数则内部委托给 [GeminiLlmClient]。
class GeminiAgentPlanner implements MediaAgentPlanner {
  GeminiAgentPlanner({
    this.llmClient,
    this.apiKey = '',
    this.model = 'gemini-2.5-flash',
    this.client,
  });

  final LlmClient? llmClient;
  final String apiKey;
  final String model;
  final http.Client? client;

  @override
  Future<AgentIntent> plan(String request) async {
    final existing = llmClient;
    if (existing != null) {
      return LlmAgentPlanner(client: existing).plan(request);
    }
    if (apiKey.trim().isEmpty) {
      throw const AgentPlannerException('尚未配置 Gemini API Key');
    }
    final ownsClient = client == null;
    final requestClient = client ?? http.Client();
    try {
      final gemini = GeminiLlmClient(
        apiKey: apiKey.trim(),
        model: model,
        httpClient: requestClient,
        requestTimeout: const Duration(seconds: 45),
      );
      return await LlmAgentPlanner(client: gemini).plan(request);
    } finally {
      if (ownsClient) requestClient.close();
    }
  }
}
