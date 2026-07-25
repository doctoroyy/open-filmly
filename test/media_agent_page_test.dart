import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/intelligence/agent_conversation_repository.dart';
import 'package:open_filmly/data/intelligence/agent_models.dart';
import 'package:open_filmly/data/intelligence/agent_run_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/features/intelligence/media_agent_page.dart';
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
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          intelligenceDatabaseProvider.overrideWithValue(intelligence),
        ],
        child: const MaterialApp(home: MediaAgentPage()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('starts as a local draft instead of a blank Agent landing page', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('New conversation'), findsNWidgets(2));
    expect(find.byKey(const Key('agent_conversation_empty')), findsOneWidget);
    expect(find.byKey(const Key('agent_new_conversation')), findsOneWidget);
    expect(find.byKey(const Key('agent_request_input')), findsOneWidget);
    expect(find.byKey(const Key('agent_toggle_archived')), findsOneWidget);
  });

  testWidgets('shows persisted conversations in a desktop history rail', (
    tester,
  ) async {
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

    await pumpPage(tester);

    expect(find.byKey(const Key('agent_conversation_history')), findsOneWidget);
    expect(find.byKey(const Key('agent_conversation_health')), findsOneWidget);
    expect(find.text('影视库健康度'), findsNWidgets(2));
    expect(find.text('你有 2,277 个影视项目。'), findsNWidgets(2));
  });

  testWidgets('renders persisted media and timestamp results as action rows', (
    tester,
  ) async {
    final repository = AgentConversationRepository(intelligence);
    await repository.create(id: 'results', title: '继续观看');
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
      content: '找到一部尚未看完的内容。',
      resultItems: const [
        AgentResultItem(
          action: AgentResultAction.playAt,
          mediaId: 'media-1',
          title: '怪奇物语',
          subtitle: '31:08 / 52:00 · 已看 60%',
          startMs: 1868000,
        ),
        AgentResultItem(
          action: AgentResultAction.openMedia,
          mediaId: 'media-2',
          title: '唐朝诡事录',
          subtitle: '元数据 · 缺少海报',
          category: '元数据',
          evidence: AgentResultEvidence.confirmed,
        ),
      ],
    );

    await pumpPage(tester);

    expect(
      find.byKey(const Key('agent_result_list_results-model')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('agent_result_results-model_0')),
      findsOneWidget,
    );
    expect(find.text('怪奇物语'), findsOneWidget);
    expect(find.text('播放 31:08'), findsOneWidget);
    expect(find.text('唐朝诡事录'), findsOneWidget);
    expect(find.text('确定'), findsOneWidget);
    expect(
      find.byKey(const Key('agent_result_evidence_results-model_1')),
      findsOneWidget,
    );
    expect(find.text('查看'), findsOneWidget);
  });

  testWidgets('collapses long result lists and expands on demand', (
    tester,
  ) async {
    final repository = AgentConversationRepository(intelligence);
    await repository.create(id: 'many', title: '大量结果');
    await repository.appendMessage(
      conversationId: 'many',
      id: 'many-user',
      role: AgentConversationRole.user,
      content: '最近加入',
    );
    await repository.appendMessage(
      conversationId: 'many',
      id: 'many-model',
      role: AgentConversationRole.model,
      content: '找到 15 部相关作品。',
      resultItems: [
        for (var i = 0; i < 15; i++)
          AgentResultItem(
            action: AgentResultAction.openMedia,
            mediaId: 'media-$i',
            title: '作品 $i',
            subtitle: '样例 $i',
          ),
      ],
    );

    await pumpPage(tester);

    expect(find.byKey(const Key('agent_result_many-model_0')), findsOneWidget);
    expect(find.byKey(const Key('agent_result_many-model_11')), findsOneWidget);
    expect(find.byKey(const Key('agent_result_many-model_12')), findsNothing);
    expect(find.byKey(const Key('agent_result_expand_many-model')), findsOneWidget);
    expect(find.textContaining('展开其余 3 项'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent_result_expand_many-model')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('agent_result_many-model_14')), findsOneWidget);
    expect(find.textContaining('收起结果列表'), findsOneWidget);
  });

  testWidgets('opens an inline plan detail drawer on wide desktops', (
    tester,
  ) async {
    final conversations = AgentConversationRepository(intelligence);
    final runs = AgentRunRepository(intelligence);
    final plan = MediaAgentPlan(
      id: 'plan-wide',
      operation: MediaAgentOperation.smartCollection,
      title: '科幻片合集',
      description: 'Preview several titles before creating the collection.',
      preview: List.generate(
        5,
        (index) => AgentPreviewItem(
          title: 'Title $index',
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
      content: '已准备计划。',
      planId: plan.id,
    );
    await runs.assignConversation(plan.id, 'sci-fi');

    await pumpPage(tester, size: const Size(1400, 900));

    expect(find.byKey(const Key('agent_plan_panel')), findsOneWidget);
    expect(find.text('View all 5 titles'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent_open_plan_detail_plan-wide')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('agent_plan_detail_drawer')), findsOneWidget);
    expect(find.byKey(const Key('agent_plan_preview_4')), findsOneWidget);
    expect(find.text('Title 4'), findsOneWidget);
  });

  testWidgets('a confirmed plan still offers an explicit cancel action', (
    tester,
  ) async {
    final conversations = AgentConversationRepository(intelligence);
    final runs = AgentRunRepository(intelligence);
    final plan = MediaAgentPlan(
      id: 'cancel-plan',
      operation: MediaAgentOperation.smartCollection,
      title: 'Temporary collection',
      description: 'Review before creating a temporary collection.',
      preview: const [
        AgentPreviewItem(
          title: 'Example title',
          detail: '1999',
          mediaId: 'media-1',
        ),
      ],
      createdAt: DateTime(2026, 7, 25),
    );
    await runs.create(plan);
    await runs.setStatus(plan.id, MediaAgentRunStatus.confirmed);
    await conversations.create(id: 'cancel-chat', title: 'Cancel a plan');
    await conversations.appendMessage(
      conversationId: 'cancel-chat',
      id: 'cancel-user',
      role: AgentConversationRole.user,
      content: 'Create a temporary collection',
    );
    await conversations.appendMessage(
      conversationId: 'cancel-chat',
      id: 'cancel-model',
      role: AgentConversationRole.model,
      content: 'The plan is confirmed.',
      planId: plan.id,
    );
    await runs.assignConversation(plan.id, 'cancel-chat');

    await pumpPage(tester);

    expect(find.byKey(const Key('agent_execute_plan_button')), findsWidgets);
    expect(find.byKey(const Key('agent_cancel_plan_button')), findsWidgets);
  });

  testWidgets('lists archived conversations from the rail toggle', (
    tester,
  ) async {
    final repository = AgentConversationRepository(intelligence);
    await repository.create(id: 'active', title: '活跃对话');
    await repository.create(id: 'old', title: '归档对话');
    await repository.setArchived('old', archived: true);

    await pumpPage(tester);
    expect(find.text('活跃对话'), findsWidgets);
    expect(find.text('归档对话'), findsNothing);

    await tester.tap(find.byKey(const Key('agent_toggle_archived')));
    await tester.pumpAndSettle();

    expect(find.text('归档对话'), findsWidgets);
    expect(find.text('Active conversations'), findsOneWidget);
  });

  testWidgets('shows a verified receipt without fake subtitle undo', (
    tester,
  ) async {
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

    await pumpPage(tester);

    expect(find.byKey(const Key('agent_plan_receipt')), findsOneWidget);
    expect(find.text('Verified'), findsOneWidget);
    expect(find.textContaining('验证到 2 个字幕文件'), findsOneWidget);
    expect(find.byKey(const Key('agent_undo_plan_button')), findsNothing);
  });
}
