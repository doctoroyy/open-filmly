import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/core/router/app_router.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/models/app_config.dart';
import 'package:open_filmly/data/models/library_shelf.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/features/home/me_page.dart';
import 'package:open_filmly/features/intelligence/media_agent_page.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/providers/intelligence_providers.dart';

void main() {
  late AppDatabase appDb;
  late IntelligenceDatabase intelligence;

  setUp(() {
    appDb = AppDatabase(NativeDatabase.memory());
    intelligence = IntelligenceDatabase.inMemory();
  });

  tearDown(() async {
    await intelligence.close();
    await appDb.close();
  });

  testWidgets('MePage 收敛为单一 Filmly Agent 入口，移除旧的多重 AI 入口', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          configProvider.overrideWithBuild((ref, _) async => const AppConfig()),
          libraryShelfCountsProvider.overrideWith(
            (ref) async => const <LibraryShelf, int>{},
          ),
          favoritesProvider.overrideWith((ref) async => const []),
        ],
        child: const MaterialApp(home: Scaffold(body: MePage())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('me_filmly_agent_entry')), findsOneWidget);
    expect(find.text('Filmly Agent'), findsOneWidget);
    expect(find.text('找片、体检与媒体库整理'), findsOneWidget);

    // 确认旧的堆砌入口已彻底移除
    expect(find.text('观看记忆'), findsNothing);
    expect(find.text('智能合集'), findsNothing);
    expect(find.text('媒体智能引擎'), findsNothing);
    expect(find.text('影音助手'), findsNothing);
  });

  testWidgets('桌面侧边栏仅保留唯一 Filmly Agent 入口，移除旧 AI 图标按钮', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = createAppRouter(initialLocation: '/agent');
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(appDb),
          intelligenceDatabaseProvider.overrideWithValue(intelligence),
          configProvider.overrideWithBuild((ref, _) async => const AppConfig()),
          libraryCountsProvider.overrideWith(
            (ref) async => const <MediaType, int>{},
          ),
          libraryShelfCountsProvider.overrideWith(
            (ref) async => const <LibraryShelf, int>{},
          ),
          featuredMoviesProvider.overrideWith((ref) async => const []),
          featuredTvProvider.overrideWith((ref) async => const []),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sidebar_/agent')), findsOneWidget);
    expect(find.byKey(const Key('sidebar_/memory')), findsNothing);
    expect(find.byKey(const Key('sidebar_/intelligence')), findsNothing);
    expect(find.byType(MediaAgentPage), findsOneWidget);
  });

  testWidgets('旧 AI 路由平滑重定向至 /agent 并携带对应初始提示词', (tester) async {
    final cases = <String, String>{
      '/intelligence': '/agent?prompt=%2Faudit',
      '/memory': '/agent?prompt=%2Fmemory',
      '/personal-memory': '/agent?prompt=%2Fmemory',
      '/ask?q=科幻': '/agent?prompt=%2Ffind+%E7%A7%91%E5%B9%BB',
      '/ask-filmly': '/agent?prompt=%2Ffind',
      '/collections':
          '/agent?prompt=%E6%9F%A5%E7%9C%8B%E6%88%91%E7%9A%84%E6%99%BA%E8%83%BD%E5%90%88%E9%9B%86',
      '/smart-collections':
          '/agent?prompt=%E6%9F%A5%E7%9C%8B%E6%88%91%E7%9A%84%E6%99%BA%E8%83%BD%E5%90%88%E9%9B%86',
    };

    for (final entry in cases.entries) {
      final router = createAppRouter(initialLocation: entry.key);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligence),
            configProvider.overrideWithBuild(
              (ref, _) async => const AppConfig(),
            ),
            libraryCountsProvider.overrideWith(
              (ref) async => const <MediaType, int>{},
            ),
            libraryShelfCountsProvider.overrideWith(
              (ref) async => const <LibraryShelf, int>{},
            ),
            featuredMoviesProvider.overrideWith((ref) async => const []),
            featuredTvProvider.overrideWith((ref) async => const []),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        router.routeInformationProvider.value.uri.toString(),
        entry.value,
        reason: '路由 ${entry.key} 应重定向至 ${entry.value}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      router.dispose();
    }
  });
}
