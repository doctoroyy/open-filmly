import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/intelligence/agent_conversation_repository.dart';
import 'package:open_filmly/data/intelligence/agent_models.dart';
import 'package:open_filmly/data/intelligence/agent_run_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/models/app_config.dart';
import 'package:open_filmly/features/intelligence/media_agent_page.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/providers/intelligence_providers.dart';

void main() {
  late IntelligenceDatabase intelligence;

  setUp(() {
    intelligence = IntelligenceDatabase.inMemory();
  });

  tearDown(() => intelligence.close());

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(1280, 820),
    String? conversationId,
    String? initialPrompt,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          intelligenceDatabaseProvider.overrideWithValue(intelligence),
          configProvider.overrideWithBuild((ref, _) async => const AppConfig()),
          mediaByIdProvider.overrideWith((ref, id) async => null),
        ],
        child: MaterialApp(
          home: MediaAgentPage(
            conversationId: conversationId,
            initialPrompt: initialPrompt,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('桌面端极简空态渲染正常，包含标题、建议提示与统一输入栏', (tester) async {
    await pumpPage(tester);

    expect(find.byKey(const Key('agent_conversation_empty')), findsOneWidget);
    expect(find.text('Filmly Agent'), findsNWidgets(2));
    expect(find.text('体检我的影视库健康度'), findsOneWidget);
    expect(find.byKey(const Key('agent_new_conversation')), findsOneWidget);
    expect(find.byKey(const Key('agent_request_input')), findsOneWidget);
    expect(find.byKey(const Key('agent_mode_badge')), findsOneWidget);
    expect(find.textContaining('本地模式'), findsOneWidget);
  });

  testWidgets('iPhone 窄屏空态无溢出错位，显示历史抽屉与新对话按钮', (tester) async {
    await pumpPage(tester, size: const Size(390, 844));

    expect(find.byKey(const Key('agent_conversation_empty')), findsOneWidget);
    expect(find.byKey(const Key('agent_open_history')), findsOneWidget);
    expect(find.byKey(const Key('agent_new_conversation')), findsOneWidget);
    expect(find.byKey(const Key('agent_request_input')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('输入 / 自动弹出轻量斜杠命令面板并支持前缀过滤', (tester) async {
    await pumpPage(tester);

    final input = find.byKey(const Key('agent_request_input'));
    await tester.enterText(input, '/');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('agent_slash_menu')), findsOneWidget);
    expect(find.byKey(const Key('agent_slash_item_find')), findsOneWidget);
    expect(find.byKey(const Key('agent_slash_item_audit')), findsOneWidget);
    expect(find.byKey(const Key('agent_slash_item_recommend')), findsOneWidget);
    expect(find.byKey(const Key('agent_slash_item_rename')), findsOneWidget);
    expect(find.byKey(const Key('agent_slash_item_memory')), findsOneWidget);
    expect(find.byKey(const Key('agent_slash_item_clear')), findsOneWidget);

    await tester.enterText(input, '/aud');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('agent_slash_item_audit')), findsOneWidget);
    expect(find.byKey(const Key('agent_slash_item_find')), findsNothing);
  });

  testWidgets('桌面端会话侧栏展示持久化历史并支持切换查看', (tester) async {
    final repository = AgentConversationRepository(intelligence);
    await repository.create(id: 'health', title: '影视库健康度');
    await repository.appendMessage(
      conversationId: 'health',
      id: 'health-user',
      role: AgentConversationRole.user,
      content: '分析我的影视库健康度',
    );
    await repository.appendMessage(
      conversationId: 'health',
      id: 'health-model',
      role: AgentConversationRole.model,
      content: '你有 2,277 个影视项目。',
    );

    await pumpPage(tester, conversationId: 'health');

    expect(find.byKey(const Key('agent_conversation_history')), findsOneWidget);
    expect(find.byKey(const Key('agent_conversation_health')), findsOneWidget);
    expect(find.text('你有 2,277 个影视项目。'), findsOneWidget);
  });

  testWidgets('紧凑可折叠 Tool Call 步骤条默认折叠，点击展开显示参数与摘要', (tester) async {
    final repository = AgentConversationRepository(intelligence);
    await repository.create(id: 'trace-chat', title: '找片记录');
    await repository.appendMessage(
      conversationId: 'trace-chat',
      id: 'trace-user',
      role: AgentConversationRole.user,
      content: '/find 科幻',
    );
    await repository.appendMessage(
      conversationId: 'trace-chat',
      id: 'trace-model',
      role: AgentConversationRole.model,
      content: '为你找到 3 部科幻片。',
      toolTraces: const [
        AgentToolTrace(
          callId: 'call-1',
          toolName: 'search_library',
          displayName: '检索影视库',
          arguments: {'query': '科幻', 'limit': 10},
          isRunning: false,
          success: true,
          summary: '命中 3 部影片',
          durationMs: 42,
        ),
      ],
    );

    await pumpPage(tester, conversationId: 'trace-chat');

    expect(find.byKey(const Key('agent_tool_trace_trace-model')), findsOneWidget);
    expect(find.text('检索影视库'), findsWidgets);
    expect(find.text('42ms'), findsWidgets);

    // 点击展开步骤条详情
    await tester.tap(find.byKey(const Key('agent_tool_trace_toggle_trace-model')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('agent_tool_trace_details_trace-model')),
      findsOneWidget,
    );
    expect(find.textContaining('"query":"科幻"'), findsOneWidget);
  });

  testWidgets('内联海报横条渲染结果、时间码与证据标签，超长列表支持展开与收起', (tester) async {
    final repository = AgentConversationRepository(intelligence);
    await repository.create(id: 'results', title: '找片结果');
    await repository.appendMessage(
      conversationId: 'results',
      id: 'results-user',
      role: AgentConversationRole.user,
      content: '继续看',
    );
    await repository.appendMessage(
      conversationId: 'results',
      id: 'results-model',
      role: AgentConversationRole.model,
      content: '找到相关影片。',
      resultItems: [
        const AgentResultItem(
          action: AgentResultAction.playAt,
          mediaId: 'media-1',
          title: '怪奇物语',
          subtitle: '已看 60%',
          startMs: 1868000,
        ),
        const AgentResultItem(
          action: AgentResultAction.openMedia,
          mediaId: 'media-2',
          title: '唐朝诡事录',
          subtitle: '缺少海报',
          evidence: AgentResultEvidence.confirmed,
        ),
        for (var i = 2; i < 15; i++)
          AgentResultItem(
            action: AgentResultAction.openMedia,
            mediaId: 'media-$i',
            title: '作品 $i',
            subtitle: '2024',
          ),
      ],
    );

    await pumpPage(tester, conversationId: 'results');

    expect(find.byKey(const Key('agent_result_list_results-model')), findsOneWidget);
    expect(find.byKey(const Key('agent_result_results-model_0')), findsOneWidget);
    expect(find.text('怪奇物语'), findsOneWidget);
    expect(find.text('播放 31:08'), findsOneWidget);
    expect(find.text('确定'), findsOneWidget);
    expect(
      find.byKey(const Key('agent_result_evidence_results-model_1')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('agent_result_expand_results-model')), findsOneWidget);
    expect(find.textContaining('展开其余 3 项'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent_result_expand_results-model')));
    await tester.pumpAndSettle();

    expect(find.textContaining('收起结果列表'), findsOneWidget);
  });

  testWidgets('Action Plan 审批卡片支持待审批按钮、详情抽屉与已验证回执', (tester) async {
    final conversations = AgentConversationRepository(intelligence);
    final runs = AgentRunRepository(intelligence);
    final plan = MediaAgentPlan(
      id: 'plan-wide',
      operation: MediaAgentOperation.smartCollection,
      title: '科幻片合集',
      description: '预览多部影片后再创建智能合集。',
      preview: List.generate(
        5,
        (index) => AgentPreviewItem(
          title: '影片 $index',
          detail: '202$index',
          mediaId: 'media-$index',
        ),
      ),
      createdAt: DateTime(2026, 7, 22),
    );
    await runs.create(plan);
    await conversations.create(id: 'sci-fi', title: '科幻片智能合集');
    await conversations.appendMessage(
      conversationId: 'sci-fi',
      id: 'sci-fi-user',
      role: AgentConversationRole.user,
      content: '建一个科幻片合集',
    );
    await conversations.appendMessage(
      conversationId: 'sci-fi',
      id: 'sci-fi-model',
      role: AgentConversationRole.model,
      content: '已生成变更计划，请确认。',
      planId: plan.id,
    );
    await runs.assignConversation(plan.id, 'sci-fi');

    await pumpPage(
      tester,
      size: const Size(1400, 900),
      conversationId: 'sci-fi',
    );

    expect(find.byKey(const Key('agent_plan_panel')), findsOneWidget);
    expect(find.byKey(const Key('agent_confirm_plan_button')), findsOneWidget);
    expect(find.byKey(const Key('agent_cancel_plan_button')), findsOneWidget);
    expect(find.text('批准执行'), findsOneWidget);
    expect(find.text('查看全部 5 项'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent_open_plan_detail_plan-wide')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('agent_plan_detail_drawer')), findsOneWidget);
    expect(find.byKey(const Key('agent_plan_preview_4')), findsOneWidget);
    expect(find.text('影片 4'), findsOneWidget);
  });

  testWidgets('已完成的字幕计划展示已验证回执且不提供伪撤销按钮', (tester) async {
    final conversations = AgentConversationRepository(intelligence);
    final runs = AgentRunRepository(intelligence);
    final plan = MediaAgentPlan(
      id: 'subtitle-receipt',
      operation: MediaAgentOperation.batchSubtitles,
      title: '批量生成字幕',
      description: '为一个本地视频生成 AI 字幕。',
      preview: const [
        AgentPreviewItem(title: '示例影片', detail: '未发现字幕旁车', mediaId: 'media-1'),
      ],
      createdAt: DateTime(2026, 7, 25),
    );
    await runs.create(plan);
    await runs.setStatus(
      plan.id,
      MediaAgentRunStatus.succeeded,
      result: const {'summary': '计划 1 项；生成 1 项；验证到 2 个字幕文件。', 'verified': true},
    );
    await conversations.create(id: 'subtitle-chat', title: '字幕修复');
    await conversations.appendMessage(
      conversationId: 'subtitle-chat',
      id: 'subtitle-user',
      role: AgentConversationRole.user,
      content: '生成字幕',
    );
    await conversations.appendMessage(
      conversationId: 'subtitle-chat',
      id: 'subtitle-model',
      role: AgentConversationRole.model,
      content: '字幕任务已完成。',
      planId: plan.id,
    );
    await runs.assignConversation(plan.id, 'subtitle-chat');

    await pumpPage(tester, conversationId: 'subtitle-chat');

    expect(find.byKey(const Key('agent_plan_receipt')), findsOneWidget);
    expect(find.text('已验证'), findsOneWidget);
    expect(find.textContaining('验证到 2 个字幕文件'), findsOneWidget);
    expect(find.byKey(const Key('agent_undo_plan_button')), findsNothing);
  });
}
