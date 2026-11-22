import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../data/intelligence/agent_models.dart';
import 'agent_event.dart';
import 'agent_tool_registry.dart';

/// Filmly Agent v2 统一 ReAct 运行时循环。
///
/// - 斜杠命令：无需 LLM Key，直接调度正交工具并产出统一 `AgentEvent` 流。
/// - 在线模式（配置 Gemini API Key）：多轮 Function Calling ReAct 循环（最多 6 轮），
///   支持共享 Apple 原生 `http.Client` 与中途取消。
/// - 本地模式（未配置 API Key）：本地意图路由器，严格复用同一套工具与事件流协议。
class AgentLoop {
  AgentLoop({
    required this.registry,
    this.geminiApiKey = '',
    this.model = 'gemini-2.5-flash',
    this.httpClient,
    this.maxSteps = 6,
    this.requestTimeout = const Duration(seconds: 45),
  });

  final AgentToolRegistry registry;
  final String geminiApiKey;
  final String model;
  final http.Client? httpClient;
  final int maxSteps;
  final Duration requestTimeout;

  bool get hasApiKey => geminiApiKey.trim().isNotEmpty;

  String get modeLabel {
    if (!hasApiKey) return '本地模式';
    if (model == 'gemini-2.5-flash') return 'Gemini 2.5 Flash';
    return model;
  }

  Stream<AgentEvent> runTurn({
    required String prompt,
    List<AgentModelContextMessage> history = const [],
    AgentCancellationToken? cancelToken,
  }) async* {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) {
      yield const AgentErrorEvent(message: '请输入有效的内容或以 / 开头的命令');
      return;
    }
    if (cancelToken?.isCancelled == true) return;

    // 1. 优先解析斜杠命令（离线/在线一致）
    final slash = AgentSlashCommands.parse(trimmed);
    if (slash != null) {
      yield* _runSlashCommand(slash, cancelToken: cancelToken);
      return;
    }

    // 2. 配置了 API Key 时进入多轮 ReAct Function Calling 循环
    if (hasApiKey) {
      yield* _runRemoteReactLoop(
        prompt: trimmed,
        history: history,
        cancelToken: cancelToken,
      );
      return;
    }

    // 3. 未配置 API Key 时走本地规则执行器，严格输出同一事件流
    yield* _runLocalExecutor(prompt: trimmed, cancelToken: cancelToken);
  }

  Stream<AgentEvent> _runSlashCommand(
    ParsedSlashCommand command, {
    AgentCancellationToken? cancelToken,
  }) async* {
    if (command.type == AgentSlashCommandType.clear) {
      const text = '已清空当前对话并准备开启新会话。';
      yield const AgentTextDeltaEvent(delta: text);
      yield const AgentTurnCompleteEvent(
        finalText: text,
        toolTraces: [],
        resultItems: [],
      );
      return;
    }

    yield AgentThinkingEvent(text: '正在执行 ${command.spec.command}…');

    final traces = <AgentToolTrace>[];
    final resultItems = <AgentResultItem>[];
    MediaAgentPlan? plan;
    late final String finalText;

    switch (command.type) {
      case AgentSlashCommandType.find:
        final query = command.argument;
        if (query.isEmpty) {
          finalText = '请在 `/find` 后输入关键词，例如：`/find 科幻` 或 `/find 诺兰`。';
          break;
        }
        final searchOut = await _executeToolStep(
          toolName: 'search_library',
          arguments: {'query': query},
          traces: traces,
          resultItems: resultItems,
          cancelToken: cancelToken,
        );
        for (final event in searchOut.events) {
          yield event;
        }
        if (cancelToken?.isCancelled == true) return;

        // 若媒体库未直接命中，自动追加对白场景检索
        if (searchOut.result.resultItems.isEmpty &&
            registry.find('search_dialogue') != null) {
          final dialogueOut = await _executeToolStep(
            toolName: 'search_dialogue',
            arguments: {'query': query},
            traces: traces,
            resultItems: resultItems,
            cancelToken: cancelToken,
          );
          for (final event in dialogueOut.events) {
            yield event;
          }
          if (cancelToken?.isCancelled == true) return;
          finalText = dialogueOut.result.resultItems.isNotEmpty
              ? '在已索引对白与场景中为“$query”找到 ${dialogueOut.result.resultItems.length} 条线索，点击下方条目可直接跳转。'
              : '未在媒体库或字幕索引中找到与“$query”相关的内容。';
        } else {
          finalText = _formatLocalReply('search_library', searchOut.result);
        }

      case AgentSlashCommandType.audit:
        final scope = _parseAuditScope(command.argument);
        final out = await _executeToolStep(
          toolName: 'library_overview',
          arguments: {'scope': scope},
          traces: traces,
          resultItems: resultItems,
          cancelToken: cancelToken,
        );
        for (final event in out.events) {
          yield event;
        }
        if (cancelToken?.isCancelled == true) return;
        finalText = _formatLocalReply('library_overview', out.result);

      case AgentSlashCommandType.recommend:
        final out = await _executeToolStep(
          toolName: 'recommend_media',
          arguments: {
            if (command.argument.isNotEmpty) 'preference': command.argument,
          },
          traces: traces,
          resultItems: resultItems,
          cancelToken: cancelToken,
        );
        for (final event in out.events) {
          yield event;
        }
        if (cancelToken?.isCancelled == true) return;
        finalText = _formatLocalReply('recommend_media', out.result);

      case AgentSlashCommandType.rename:
        final out = await _executeToolStep(
          toolName: 'propose_library_maintenance',
          arguments: {
            'action': 'naming',
            if (command.argument.isNotEmpty) 'query': command.argument,
          },
          traces: traces,
          resultItems: resultItems,
          cancelToken: cancelToken,
        );
        for (final event in out.events) {
          yield event;
        }
        if (cancelToken?.isCancelled == true) return;
        plan = out.result.plan;
        if (plan != null) {
          yield AgentPlanProposalEvent(plan: plan);
        }
        finalText = _formatLocalReply(
          'propose_library_maintenance',
          out.result,
        );

      case AgentSlashCommandType.memory:
        final out = await _executeToolStep(
          toolName: 'get_watch_memory',
          arguments: const {},
          traces: traces,
          resultItems: resultItems,
          cancelToken: cancelToken,
        );
        for (final event in out.events) {
          yield event;
        }
        if (cancelToken?.isCancelled == true) return;
        finalText = _formatLocalReply('get_watch_memory', out.result);

      case AgentSlashCommandType.clear:
        finalText = '';
    }

    if (cancelToken?.isCancelled == true) return;
    yield AgentTextDeltaEvent(delta: finalText);
    yield AgentTurnCompleteEvent(
      finalText: finalText,
      toolTraces: List.unmodifiable(traces),
      resultItems: _dedupeResultItems(resultItems),
      plan: plan,
    );
  }

  Stream<AgentEvent> _runRemoteReactLoop({
    required String prompt,
    required List<AgentModelContextMessage> history,
    AgentCancellationToken? cancelToken,
  }) async* {
    yield const AgentThinkingEvent(text: '正在思考并规划工具调用…');

    final contents = <Map<String, dynamic>>[
      for (final message in history)
        if (message.content.trim().isNotEmpty)
          {
            'role': message.role == AgentConversationRole.model
                ? 'model'
                : 'user',
            'parts': [
              {'text': message.content.trim()},
            ],
          },
      {
        'role': 'user',
        'parts': [
          {'text': prompt},
        ],
      },
    ];

    final ownClient = httpClient == null;
    final client = httpClient ?? http.Client();
    final traces = <AgentToolTrace>[];
    final resultItems = <AgentResultItem>[];
    MediaAgentPlan? latestPlan;
    var finalReply = '';

    try {
      final endpoint = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
      );

      for (var step = 0; step < maxSteps; step++) {
        if (cancelToken?.isCancelled == true) return;

        final requestBody = jsonEncode({
          'systemInstruction': {
            'parts': [
              {'text': _systemInstruction},
            ],
          },
          'contents': contents,
          'tools': [
            {'functionDeclarations': registry.functionDeclarations},
          ],
          'generationConfig': {'temperature': 0.2, 'maxOutputTokens': 1024},
        });

        final response = await _postWithCancel(
          client: client,
          endpoint: endpoint,
          headers: {
            'Content-Type': 'application/json',
            'x-goog-api-key': geminiApiKey.trim(),
          },
          body: requestBody,
          cancelToken: cancelToken,
        );
        if (response == null || cancelToken?.isCancelled == true) return;

        if (response.statusCode == 401 || response.statusCode == 403) {
          yield const AgentErrorEvent(
            message: 'Gemini API Key 无效或无权限，请在设置中检查后重试。',
            isMissingKey: true,
          );
          return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          yield AgentErrorEvent(
            message: '模型请求失败（HTTP ${response.statusCode}），请稍后重试。',
          );
          return;
        }

        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        final candidates = decoded is Map ? decoded['candidates'] : null;
        final candidate = candidates is List && candidates.isNotEmpty
            ? candidates.first
            : null;
        final content = candidate is Map ? candidate['content'] : null;
        final parts = content is Map && content['parts'] is List
            ? content['parts'] as List
            : const [];

        final functionCalls = <Map<String, dynamic>>[];
        final textBuffer = StringBuffer();

        for (final part in parts) {
          if (part is! Map) continue;
          if (part['functionCall'] is Map) {
            functionCalls.add(
              Map<String, dynamic>.from(part['functionCall'] as Map),
            );
          }
          if (part['text'] != null) {
            textBuffer.write(part['text'].toString());
          }
        }

        if (functionCalls.isNotEmpty) {
          contents.add({
            'role': 'model',
            'parts': [
              if (textBuffer.toString().trim().isNotEmpty)
                {'text': textBuffer.toString().trim()},
              for (final call in functionCalls) {'functionCall': call},
            ],
          });

          final responseParts = <Map<String, dynamic>>[];
          for (final call in functionCalls) {
            if (cancelToken?.isCancelled == true) return;
            final toolName = call['name']?.toString() ?? '';
            final rawArgs = call['args'];
            final toolArgs = rawArgs is Map
                ? rawArgs.map((k, v) => MapEntry(k.toString(), v))
                : <String, dynamic>{};

            final stepOut = await _executeToolStep(
              toolName: toolName,
              arguments: toolArgs,
              traces: traces,
              resultItems: resultItems,
              cancelToken: cancelToken,
            );
            for (final event in stepOut.events) {
              yield event;
            }
            if (cancelToken?.isCancelled == true) return;

            if (stepOut.result.plan != null) {
              latestPlan = stepOut.result.plan;
              yield AgentPlanProposalEvent(plan: latestPlan!);
            }

            responseParts.add({
              'functionResponse': {
                'name': toolName,
                'response': {
                  'success': stepOut.result.success,
                  'summary': stepOut.result.summary,
                  ...stepOut.result.output,
                },
              },
            });
          }

          contents.add({'role': 'user', 'parts': responseParts});
          yield const AgentThinkingEvent(text: '正在汇总工具结果…');
          continue;
        }

        finalReply = textBuffer.toString().trim();
        break;
      }

      if (cancelToken?.isCancelled == true) return;

      final resolvedText = finalReply.isNotEmpty
          ? finalReply
          : (latestPlan != null ? '已为你生成可审批的操作计划，请在下方确认后再执行。' : '处理完成。');

      for (final chunk in _chunkText(resolvedText)) {
        if (cancelToken?.isCancelled == true) return;
        yield AgentTextDeltaEvent(delta: chunk);
      }
      yield AgentTurnCompleteEvent(
        finalText: resolvedText,
        toolTraces: List.unmodifiable(traces),
        resultItems: _dedupeResultItems(resultItems),
        plan: latestPlan,
      );
    } on TimeoutException {
      yield const AgentErrorEvent(message: '连接模型超时，请检查网络或代理设置后重试。');
    } catch (error) {
      if (cancelToken?.isCancelled == true) return;
      yield AgentErrorEvent(message: 'Agent 执行失败：$error');
    } finally {
      if (ownClient) {
        client.close();
      }
    }
  }

  Stream<AgentEvent> _runLocalExecutor({
    required String prompt,
    AgentCancellationToken? cancelToken,
  }) async* {
    yield const AgentThinkingEvent(text: '本地模式解析意图中…');
    if (cancelToken?.isCancelled == true) return;

    final route = _routeLocalIntent(prompt);
    if (route == null) {
      yield const AgentErrorEvent(
        message:
            '当前为本地模式，无法理解该自由自然语言请求。可配置 Gemini API Key 开启完整对话，或使用 /find、/audit、/recommend、/rename、/memory 命令。',
        isMissingKey: true,
      );
      return;
    }

    final traces = <AgentToolTrace>[];
    final resultItems = <AgentResultItem>[];
    final stepOut = await _executeToolStep(
      toolName: route.toolName,
      arguments: route.arguments,
      traces: traces,
      resultItems: resultItems,
      cancelToken: cancelToken,
    );
    for (final event in stepOut.events) {
      yield event;
    }
    if (cancelToken?.isCancelled == true) return;

    final plan = stepOut.result.plan;
    if (plan != null) {
      yield AgentPlanProposalEvent(plan: plan);
    }

    final replyText = route.customReplyPrefix != null
        ? '${route.customReplyPrefix}\n${_formatLocalReply(route.toolName, stepOut.result)}'
        : _formatLocalReply(route.toolName, stepOut.result);

    yield AgentTextDeltaEvent(delta: replyText);
    yield AgentTurnCompleteEvent(
      finalText: replyText,
      toolTraces: List.unmodifiable(traces),
      resultItems: _dedupeResultItems(resultItems),
      plan: plan,
    );
  }

  Future<({List<AgentEvent> events, AgentToolExecutionResult result})>
  _executeToolStep({
    required String toolName,
    required Map<String, dynamic> arguments,
    required List<AgentToolTrace> traces,
    required List<AgentResultItem> resultItems,
    AgentCancellationToken? cancelToken,
  }) async {
    final callId = 'call-${DateTime.now().microsecondsSinceEpoch}-${traces.length}';
    final displayName = registry.find(toolName)?.displayName ?? toolName;
    final events = <AgentEvent>[
      AgentToolCallStartEvent(
        callId: callId,
        toolName: toolName,
        displayName: displayName,
        arguments: arguments,
      ),
    ];

    final watch = Stopwatch()..start();
    final result = await registry.invoke(toolName, arguments);
    watch.stop();

    if (cancelToken?.isCancelled == true) {
      return (events: events, result: result);
    }

    final trace = AgentToolTrace(
      callId: callId,
      toolName: toolName,
      displayName: displayName,
      arguments: arguments,
      isRunning: false,
      success: result.success,
      summary: result.summary,
      durationMs: watch.elapsedMilliseconds,
      output: result.output,
    );
    traces.add(trace);
    resultItems.addAll(result.resultItems);

    events.add(
      AgentToolCallResultEvent(
        callId: callId,
        toolName: toolName,
        displayName: displayName,
        success: result.success,
        summary: result.summary,
        durationMs: watch.elapsedMilliseconds,
        output: result.output,
        resultItems: result.resultItems,
      ),
    );
    return (events: events, result: result);
  }

  Future<http.Response?> _postWithCancel({
    required http.Client client,
    required Uri endpoint,
    required Map<String, String> headers,
    required String body,
    AgentCancellationToken? cancelToken,
  }) async {
    final future = client
        .post(endpoint, headers: headers, body: body)
        .timeout(requestTimeout);
    if (cancelToken == null) return future;
    return Future.any<http.Response?>([
      future,
      cancelToken.onCancelled.then((_) => null),
    ]);
  }

  _LocalToolRoute? _routeLocalIntent(String prompt) {
    final lower = prompt.toLowerCase();

    // 破坏性删除意图：绝不静默删文件，改为只读重复/体检报告
    if (RegExp(r'删除|移除|清空|rm\b|delete|remove\s+files?').hasMatch(lower)) {
      final scope = RegExp(r'重复|duplicate').hasMatch(lower)
          ? 'duplicates'
          : 'health';
      return _LocalToolRoute(
        toolName: 'library_overview',
        arguments: {'scope': scope},
        customReplyPrefix: '为保障媒体文件安全，Agent 不会静默删除文件；已为你执行只读检查：',
      );
    }

    // 写操作提案：智能合集
    if (RegExp(r'建一个|创建.*合集|新建.*合集|生成.*合集|智能合集').hasMatch(lower) &&
        !RegExp(r'查看|列出|有哪些|list').hasMatch(lower)) {
      final nameMatch = RegExp(r'[「"“](.+?)[」"”]').firstMatch(prompt);
      final collectionName = nameMatch?.group(1)?.trim();
      final withoutName = nameMatch == null
          ? prompt
          : prompt.replaceFirst(nameMatch.group(0)!, '');
      final stripped = withoutName
          .replaceAll(
            RegExp(r'帮我|用|按|把|建一个|创建|新建|生成|智能合集|合集|名叫|叫做|叫|一下|吧|的'),
            '',
          )
          .trim();
      final fallbackQuery = (collectionName ?? prompt)
          .replaceAll(RegExp(r'[「」"“”]|精选|合集|片单'), '')
          .trim();
      final query = stripped.isNotEmpty
          ? stripped
          : (fallbackQuery.isNotEmpty ? fallbackQuery : prompt);
      return _LocalToolRoute(
        toolName: 'propose_smart_collection',
        arguments: {
          'collectionName':
              collectionName ?? (query.isEmpty ? '智能合集' : query),
          'query': query,
        },
      );
    }

    // 写操作提案：元数据重新匹配
    if (RegExp(
      r'重新匹配|修正.*匹配|重新刮削|修复.*元数据|rematch|rescrape',
    ).hasMatch(lower)) {
      final query = prompt
          .replaceAll(
            RegExp(
              r'帮我|重新匹配|修正|匹配|重新刮削|刮削|修复|元数据|一下|的|rematch|rescrape',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
      return _LocalToolRoute(
        toolName: 'propose_fix_metadata',
        arguments: {'query': query},
      );
    }

    // 写操作提案：命名规范 dry-run
    if (RegExp(r'命名|重命名|文件名|rename').hasMatch(lower)) {
      final query = prompt
          .replaceAll(
            RegExp(
              r'帮我|检查|整理|规范|批量|重命名|命名|文件名|计划|dry.?run|rename|一下|的',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
      return _LocalToolRoute(
        toolName: 'propose_library_maintenance',
        arguments: {'action': 'naming', if (query.isNotEmpty) 'query': query},
      );
    }

    // 写操作提案：批量生成字幕
    if (RegExp(r'字幕|subtitle').hasMatch(lower) &&
        RegExp(r'生成|批量|补|generate|batch').hasMatch(lower)) {
      final query = prompt
          .replaceAll(
            RegExp(
              r'帮我|批量|生成|补全|补|缺失|没有|字幕|影片|电影|subtitle|batch|generate|一下|的',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
      return _LocalToolRoute(
        toolName: 'propose_library_maintenance',
        arguments: {
          'action': 'subtitles',
          if (query.isNotEmpty) 'query': query,
        },
      );
    }

    // 写操作提案：重建 AI 索引
    if (RegExp(r'索引|index').hasMatch(lower) &&
        RegExp(r'重建|修复|重新|rebuild|reindex|repair').hasMatch(lower)) {
      return const _LocalToolRoute(
        toolName: 'propose_library_maintenance',
        arguments: {'action': 'reindex'},
      );
    }

    // 只读：查看智能合集
    if (RegExp(r'合集|collection').hasMatch(lower)) {
      return const _LocalToolRoute(
        toolName: 'list_collections',
        arguments: {},
      );
    }

    // 只读：观看记忆 / 继续观看 / 观看习惯
    if (RegExp(
      r'观看记忆|记忆|继续观看|继续看|接着看|观看习惯|最近看过|memory|continue\s*watching',
    ).hasMatch(lower)) {
      return const _LocalToolRoute(
        toolName: 'get_watch_memory',
        arguments: {},
      );
    }

    // 只读：推荐观影
    if (RegExp(r'推荐|今晚看|看什么|片荒|recommend').hasMatch(lower)) {
      final pref = prompt
          .replaceAll(
            RegExp(
              r'帮我|给我|推荐|几部|一部|今晚看|看什么|片荒|影片|电影|剧集|recommend|一下|的',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
      return _LocalToolRoute(
        toolName: 'recommend_media',
        arguments: {if (pref.isNotEmpty) 'preference': pref},
      );
    }

    // 只读：体检 / 统计 / 查重复 / 低画质 / 缺字幕
    if (RegExp(
      r'体检|健康度|统计|有多少|重复|低画质|缺字幕|无字幕|audit|health|stats|duplicate',
    ).hasMatch(lower)) {
      final scope = _parseAuditScope(lower);
      return _LocalToolRoute(
        toolName: 'library_overview',
        arguments: {'scope': scope},
      );
    }

    // 只读：对白 / 场景 / 台词检索
    if (RegExp(r'对白|台词|场景|哪一幕|说过|dialogue|scene').hasMatch(lower)) {
      final query = prompt
          .replaceAll(
            RegExp(
              r'帮我|找一下|查找|搜索|对白|台词|场景|哪一幕|说过|关于|的|dialogue|scene',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
      return _LocalToolRoute(
        toolName: 'search_dialogue',
        arguments: {'query': query.isEmpty ? prompt : query},
      );
    }

    // 只读：播放兼容性诊断
    if (RegExp(
      r'卡顿|发灰|无声|没声音|编码|分辨率|ffprobe|兼容|播放问题',
    ).hasMatch(lower)) {
      final query = prompt
          .replaceAll(
            RegExp(
              r'为什么|播放|卡顿|发灰|无声|没声音|检查|一下|编码|分辨率|兼容|问题|的',
            ),
            '',
          )
          .trim();
      return _LocalToolRoute(
        toolName: 'get_media_detail',
        arguments: {
          'query': query.isEmpty ? prompt : query,
          'checkPlayback': true,
        },
      );
    }

    // 只读：最近加入
    if (RegExp(r'最近加入|新加入|新入库|recently\s*added').hasMatch(lower)) {
      return const _LocalToolRoute(
        toolName: 'search_library',
        arguments: {'sortBy': 'recent'},
      );
    }

    // 只读：未观看
    if (RegExp(r'未观看|没看过|unwatched').hasMatch(lower)) {
      return const _LocalToolRoute(
        toolName: 'search_library',
        arguments: {'unwatchedOnly': true, 'sortBy': 'rating'},
      );
    }

    // 只读：找片 / 搜索
    if (RegExp(r'找|搜索|查一下|有没有|search|find').hasMatch(lower)) {
      final query = prompt
          .replaceAll(
            RegExp(
              r'帮我|找一下|找|搜索|搜一下|查一下|有没有|关于|影片|电影|剧集|片子|search|find|的',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
      return _LocalToolRoute(
        toolName: 'search_library',
        arguments: {'query': query},
      );
    }

    return null;
  }

  String _parseAuditScope(String input) {
    final lower = input.toLowerCase();
    if (RegExp(r'重复|duplicate').hasMatch(lower)) return 'duplicates';
    if (RegExp(r'低画质|480p|720p|low\s*quality').hasMatch(lower)) {
      return 'lowQuality';
    }
    if (RegExp(r'字幕|subtitle').hasMatch(lower)) return 'subtitles';
    if (RegExp(r'统计|有多少|stats').hasMatch(lower) &&
        !RegExp(r'体检|健康|health|audit').hasMatch(lower)) {
      return 'stats';
    }
    return 'health';
  }

  String _formatLocalReply(String toolName, AgentToolExecutionResult result) {
    if (!result.success) {
      return result.summary;
    }
    final out = result.output;
    switch (toolName) {
      case 'search_library':
        final count = out['count'] ?? 0;
        if (count == 0) {
          return '${result.summary}。你可以换个关键词或使用 `/recommend` 查看推荐。';
        }
        return '共找到 $count 部相关影片，点击下方海报卡片即可查看详情。';
      case 'library_overview':
        final stats = out['stats'] is Map ? out['stats'] as Map : const {};
        if (out['scope'] == 'stats') {
          return '媒体库概览：共 ${stats['totalCount'] ?? 0} 项（电影 ${stats['movieCount'] ?? 0} · 剧集 ${stats['tvCount'] ?? 0}），收藏 ${stats['favoriteCount'] ?? 0} 项，已观看 ${stats['watchedCount'] ?? 0} 项。';
        }
        return '媒体库只读体检完成（共检查 ${out['totalChecked'] ?? 0} 项）：\n'
            '· 确定问题 ${out['confirmedIssueCount'] ?? 0} 项 · 待确认候选 ${out['candidateCount'] ?? 0} 项\n'
            '· 电影 ${stats['movieCount'] ?? 0} · 剧集 ${stats['tvCount'] ?? 0} · 已观看 ${stats['watchedCount'] ?? 0}\n'
            '本次体检为只读操作，不会修改任何文件。';
      case 'get_watch_memory':
        final topGenres = out['topGenres'];
        final genreStr = topGenres is List && topGenres.isNotEmpty
            ? topGenres.take(4).join('、')
            : '暂无明显偏好';
        final continueCount = out['continueWatchingCount'] ?? 0;
        return '观看记忆摘要：\n'
            '· 正在追看 / 可继续播放：$continueCount 部\n'
            '· 常看类型：$genreStr\n'
            '点击下方条目可直接续播。';
      case 'recommend_media':
        final count = out['count'] ?? 0;
        if (count == 0) return '当前媒体库暂无待推荐的未看影片。';
        return '结合你的观看偏好与评分，挑选了 $count 部影片，点击海报可查看详情。';
      case 'search_dialogue':
        final count = out['count'] ?? 0;
        if (count == 0) {
          return '未在已索引字幕中找到匹配对白。若刚导入字幕，可先执行索引维护。';
        }
        return '在字幕与场景索引中找到 $count 条匹配记录，点击下方条目可直接跳转播放。';
      case 'list_collections':
        final count = out['count'] ?? 0;
        if (count == 0) {
          return '当前还没有智能合集。你可以对我说“建一个科幻高分合集”来生成创建方案。';
        }
        final collections = out['collections'] is List
            ? out['collections'] as List
            : const [];
        final lines = collections
            .whereType<Map>()
            .take(8)
            .map((c) => '· ${c['name']}（${c['itemCount']} 部）')
            .join('\n');
        return '当前共有 $count 个智能合集：\n$lines';
      case 'get_media_detail':
        final title = out['title']?.toString() ?? '影片';
        final year = out['year']?.toString() ?? '';
        final rating = out['rating']?.toString() ?? '';
        final header = '《$title》${year.isEmpty ? '' : ' ($year)'}${rating.isEmpty ? '' : ' · ★ $rating'}';
        final diag = out['playbackDiagnosis'];
        if (diag is Map) {
          return '$header\n已完成 ${diag['targetLabel'] ?? ''} 播放兼容性诊断，需关注提示 ${diag['attentionCount'] ?? 0} 条。';
        }
        return '$header\n${(out['overview']?.toString() ?? '').trim()}';
      case 'propose_smart_collection':
      case 'propose_fix_metadata':
      case 'propose_library_maintenance':
        final plan = result.plan;
        if (plan == null) return result.summary;
        return '已生成可审批计划 **${plan.title}**（涉及 ${plan.preview.length} 项）。\n'
            '${plan.description}\n'
            '请在下方审批卡片中确认后再执行；在批准前不会改动媒体库或文件。';
      default:
        return result.summary;
    }
  }

  List<AgentResultItem> _dedupeResultItems(List<AgentResultItem> items) {
    final seen = <String>{};
    final output = <AgentResultItem>[];
    for (final item in items) {
      final key = '${item.mediaId}|${item.action.name}|${item.startMs ?? ''}';
      if (seen.add(key)) {
        output.add(item);
      }
    }
    return List.unmodifiable(output);
  }

  Iterable<String> _chunkText(String text) sync* {
    if (text.isEmpty) return;
    const chunkSize = 48;
    for (var i = 0; i < text.length; i += chunkSize) {
      final end = (i + chunkSize < text.length) ? i + chunkSize : text.length;
      yield text.substring(i, end);
    }
  }

  static const String _systemInstruction = '''
你是 Open Filmly 的内置影视库 Agent（Filmly Agent）。
你拥有一组精简正交的本地媒体库工具，请遵循以下原则：
1. 回答简洁、克制、专业，使用简体中文。
2. 优先调用只读工具获取真实媒体库数据后再回答，绝不编造库中不存在的影片或统计数字。
3. 应用会把工具返回的影片结果渲染成可点击海报卡片，不要在正文中重复罗列冗长的影片列表。
4. 涉及写操作（创建智能合集、修正元数据、命名规范整理、批量补字幕、重建索引）必须调用对应的 propose_* 工具生成可审批计划，绝不声称已静默执行或删除任何文件。
''';
}

class _LocalToolRoute {
  const _LocalToolRoute({
    required this.toolName,
    required this.arguments,
    this.customReplyPrefix,
  });

  final String toolName;
  final Map<String, dynamic> arguments;
  final String? customReplyPrefix;
}
