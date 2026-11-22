import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/core/router/app_router.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/models/playback_progress.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/data/repositories/playback_progress_repository.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/widgets/filmly_design.dart';
import 'package:open_filmly/widgets/media_poster_card.dart';

void main() {
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late PlaybackProgressRepository progressRepo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    mediaRepo = MediaRepository(db);
    progressRepo = PlaybackProgressRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> seedSampleLibrary() async {
    await mediaRepo.upsert(
      const Media(
        id: 'movie-inception',
        title: '盗梦空间',
        year: '2010',
        type: MediaType.movie,
        path: '/movies/inception.mkv',
        rating: '8.8',
        isFavorite: true,
        detailsJson:
            '{"tmdbId":27205,"overview":"多姆·柯布是一名技艺高超的窃贼，擅长在人们做梦时潜入意识深处窃取机密。","genres":["科幻","悬疑","动作"]}',
        dateAdded: '2026-11-20T10:00:00.000',
      ),
    );
    await mediaRepo.upsert(
      const Media(
        id: 'movie-interstellar',
        title: '星际穿越',
        year: '2014',
        type: MediaType.movie,
        path: '/movies/interstellar.mkv',
        rating: '9.0',
        detailsJson:
            '{"tmdbId":157336,"overview":"近未来地球生态恶化，一队探险家穿越虫洞为人类寻找新家园。","genres":["科幻","冒险"]}',
        dateAdded: '2026-11-21T10:00:00.000',
      ),
    );
    await mediaRepo.upsert(
      const Media(
        id: 'tv-severance',
        title: '人生切割术',
        year: '2022',
        type: MediaType.tv,
        path: '/tv/severance',
        rating: '8.7',
        detailsJson:
            '{"tmdbId":95396,"overview":"卢蒙公司员工接受记忆分离手术，工作与生活记忆彼此隔绝。","genres":["悬疑","科幻"]}',
        dateAdded: '2026-11-22T10:00:00.000',
      ),
    );
    await progressRepo.save(
      PlaybackProgress(
        mediaId: 'movie-inception',
        position: const Duration(minutes: 30),
        duration: const Duration(minutes: 148),
        completed: false,
        updatedAt: DateTime(2026, 11, 22, 12, 0),
      ),
    );
  }

  Future<void> pumpMobileApp(
    WidgetTester tester, {
    String initialLocation = '/',
    Size size = const Size(390, 844),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = createAppRouter(initialLocation: initialLocation);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp.router(
          theme: ThemeData(platform: TargetPlatform.iOS),
          routerConfig: router,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  testWidgets('MediaPosterCard hides permanent play overlay on iOS touch', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: Scaffold(
            body: SizedBox(
              width: 120,
              height: 220,
              child: MediaPosterCard(
                media: const Media(
                  id: 'm1',
                  title: '星际穿越',
                  year: '2014',
                  type: MediaType.movie,
                  path: '/m1.mkv',
                  rating: '9.0',
                ),
                onTap: () => tapped = true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // iOS 触屏下海报必须纯净无常驻播放遮罩，同时保留评分星标与触感缩放。
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    expect(find.text('9.0'), findsOneWidget);
    expect(find.byType(FilmlyTapScale), findsOneWidget);

    await tester.tap(find.byType(MediaPosterCard));
    await tester.pumpAndSettle();
    expect(tapped, isTrue);
  });

  testWidgets('Mobile HomePage renders Baomihua shelves & continue watching', (
    tester,
  ) async {
    await seedSampleLibrary();
    await pumpMobileApp(tester, initialLocation: '/');

    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.text('最近播放'), findsOneWidget);
    expect(find.text('盗梦空间'), findsWidgets);
    expect(find.text('星际穿越'), findsWidgets);
    expect(find.text('人生切割术'), findsWidgets);
  });

  testWidgets('Mobile SearchPage shows quick shortcuts and poster results', (
    tester,
  ) async {
    await seedSampleLibrary();
    await pumpMobileApp(tester, initialLocation: '/search');

    expect(find.text('快速探索'), findsOneWidget);
    expect(find.text('最近入库'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '盗梦');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('盗梦空间'), findsOneWidget);
    expect(find.text('8.8'), findsOneWidget);
  });

  testWidgets('Mobile MePage displays brand card and live library stats', (
    tester,
  ) async {
    await seedSampleLibrary();
    await pumpMobileApp(tester, initialLocation: '/me');

    expect(find.text('Open Filmly'), findsOneWidget);
    expect(find.text('私人智能影音库 · 无广告纯净观影'), findsOneWidget);
    expect(find.text('影音与智能'), findsOneWidget);
    expect(find.text('浏览分类'), findsOneWidget);
    expect(find.byType(FilmlyBrandIcon), findsOneWidget);
  });

  testWidgets('Mobile MediaDetailPage renders play CTA and metadata cleanly', (
    tester,
  ) async {
    await seedSampleLibrary();
    await pumpMobileApp(
      tester,
      initialLocation: mediaDetailLocation('movie-inception'),
    );

    expect(find.text('盗梦空间'), findsWidgets);
    expect(find.text('继续播放'), findsOneWidget);
    expect(find.text('从头播放'), findsOneWidget);
    expect(find.byKey(const Key('detail_re-match_button')), findsOneWidget);

    // 二级详情页隐藏底部导航栏（iOS hidesBottomBarWhenPushed 沉浸式体验）。
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('RecentPage renders continue-watching list with progress', (
    tester,
  ) async {
    await seedSampleLibrary();
    await pumpMobileApp(tester, initialLocation: '/recent');

    expect(find.text('最近播放'), findsOneWidget);
    expect(find.text('共 1 部'), findsOneWidget);
    expect(find.text('盗梦空间'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('LibraryPage virtualizes large poster grids lazily without shrinkWrap', (
    tester,
  ) async {
    for (var i = 1; i <= 120; i++) {
      await mediaRepo.upsert(
        Media(
          id: 'movie-bulk-$i',
          title: '批量电影 $i',
          year: '2026',
          type: MediaType.movie,
          path: '/movies/bulk_$i.mkv',
          detailsJson: '{"tmdbId":${10000 + i}}',
        ),
      );
    }

    await pumpMobileApp(tester, initialLocation: '/movies');

    expect(find.text('共 120 部'), findsOneWidget);
    final grid = tester.widget<GridView>(find.byType(GridView));
    expect(grid.shrinkWrap, isFalse);
    // 虚拟化懒加载：120 部电影在 390x844 视口中仅挂载可见区及预取缓冲区的少量卡片。
    final mountedCards = tester.widgetList(find.byType(MediaPosterCard)).length;
    expect(mountedCards, lessThan(30));
    expect(mountedCards, greaterThan(0));
  });

  testWidgets(
    'MediaDetailPage uses CustomScrollView slivers and skips BackdropFilter at top',
    (tester) async {
      await seedSampleLibrary();
      await pumpMobileApp(
        tester,
        initialLocation: mediaDetailLocation('movie-inception'),
      );

      expect(find.byType(CustomScrollView), findsOneWidget);
      // 位于顶部 (t == 0) 时不挂载离屏 BackdropFilter，向下滚动后按需开启固定半径磨砂。
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
      await tester.pump();

      expect(find.byType(BackdropFilter), findsOneWidget);
    },
  );
}
