import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/models/episode.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/repositories/episode_repository.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/features/player/player_page.dart';
import 'package:open_filmly/providers/data_providers.dart';

void main() {
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late EpisodeRepository episodeRepo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    mediaRepo = MediaRepository(db);
    episodeRepo = EpisodeRepository(db);
    // 拦截 VLC 平台视图/通道，使单元测试在无原生 iOS Runner 时稳定运行。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.openfilmly.vlc_player'),
          (_) async => null,
        );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.openfilmly.vlc_player'),
          null,
        );
    await db.close();
  });

  Future<void> pumpMobilePlayer(
    WidgetTester tester, {
    required PlayerArgs args,
    Size size = const Size(852, 393),
    VoidCallback? onClose,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: PlayerPage(args: args, onClose: onClose),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets(
    '移动端横屏播放器支持锁屏防误触、左右垂直亮度/音量手势与倍速/音轨/字幕抽屉',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      await pumpMobilePlayer(
        tester,
        args: const PlayerArgs(uri: '/movies/inception.mkv', title: '盗梦空间'),
      );

      expect(find.byKey(const Key('player_back_button')), findsOneWidget);
      expect(find.byKey(const Key('player_lock_button')), findsOneWidget);
      expect(
        find.byKey(const Key('player_mobile_speed_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('player_mobile_audio_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('player_mobile_subtitle_button')),
        findsOneWidget,
      );
      // 电影无剧集列表，不显示选集按钮。
      expect(
        find.byKey(const Key('player_mobile_episodes_button')),
        findsNothing,
      );

      // 左侧向下拖动调节亮度，应出现亮度 HUD 与暗度遮罩。
      final gesture = await tester.startGesture(const Offset(180, 120));
      await gesture.moveBy(const Offset(0, 40));
      await gesture.moveBy(const Offset(0, 80));
      await tester.pump();
      expect(find.byKey(const Key('player_brightness_hud')), findsOneWidget);
      expect(
        find.byKey(const Key('player_brightness_dim_overlay')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('player_brightness_hud')), findsNothing);

      // 右侧向上拖动调节音量，应出现音量 HUD。
      final volGesture = await tester.startGesture(const Offset(680, 240));
      await volGesture.moveBy(const Offset(0, -40));
      await volGesture.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(find.byKey(const Key('player_volume_hud')), findsOneWidget);
      await volGesture.up();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('player_volume_hud')), findsNothing);

      // 右侧双击快进，应出现快进方向提示。
      await tester.tapAt(const Offset(720, 190));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(const Offset(720, 190));
      await tester.pump();
      expect(
        find.byKey(const Key('player_double_tap_forward_hint')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 800));

      // 打开倍速、音轨、字幕右侧磨砂抽屉，确保横屏矮视口下无溢出。
      await tester.tap(find.byKey(const Key('player_mobile_speed_button')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('播放倍速'), findsOneWidget);
      await tester.tap(find.byKey(const Key('player_mobile_drawer_scrim')));
      await tester.pump(const Duration(milliseconds: 220));

      await tester.tap(find.byKey(const Key('player_mobile_audio_button')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('音轨选择'), findsOneWidget);
      await tester.tap(find.byKey(const Key('player_mobile_drawer_scrim')));
      await tester.pump(const Duration(milliseconds: 220));

      await tester.tap(find.byKey(const Key('player_mobile_subtitle_button')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('字幕选择'), findsOneWidget);
      await tester.tap(find.byKey(const Key('player_mobile_drawer_scrim')));
      await tester.pump(const Duration(milliseconds: 220));

      // 点击锁屏后：顶栏/底栏隐藏，且滑动手势被彻底拦截。
      await tester.tap(find.byKey(const Key('player_lock_button')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(const Key('player_back_button')), findsNothing);
      expect(find.byKey(const Key('player_mobile_speed_button')), findsNothing);

      final lockedDrag = await tester.startGesture(const Offset(680, 220));
      await lockedDrag.moveBy(const Offset(0, -40));
      await lockedDrag.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(find.byKey(const Key('player_volume_hud')), findsNothing);
      await lockedDrag.up();
      await tester.pump(const Duration(seconds: 2));
    },
  );

  testWidgets(
    '移动端电视剧播放显示选集按钮并可打开右侧选集抽屉',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
    await mediaRepo.upsert(
      const Media(
        id: 'tv-severance',
        title: '人生切割术',
        year: '2022',
        type: MediaType.tv,
        path: '/tv/severance',
      ),
    );
    await episodeRepo.upsertAll(const [
      Episode(
        id: 'ep-s1e1',
        showId: 'tv-severance',
        seasonNumber: 1,
        episodeNumber: 1,
        title: '关于地狱的好消息',
        path: '/tv/severance/s01e01.mkv',
      ),
      Episode(
        id: 'ep-s1e2',
        showId: 'tv-severance',
        seasonNumber: 1,
        episodeNumber: 2,
        title: '半循环',
        path: '/tv/severance/s01e02.mkv',
      ),
      Episode(
        id: 'ep-s2e1',
        showId: 'tv-severance',
        seasonNumber: 2,
        episodeNumber: 1,
        title: '你好，科贝尔女士',
        path: '/tv/severance/s02e01.mkv',
      ),
    ]);

    await pumpMobilePlayer(
      tester,
      args: const PlayerArgs(
        uri: '/tv/severance/s01e01.mkv',
        title: '人生切割术 S01E01',
        mediaId: 'ep-s1e1',
        showId: 'tv-severance',
        showTitle: '人生切割术',
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(
      find.byKey(const Key('player_mobile_episodes_button')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('player_mobile_episodes_button')));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('第 1 季'), findsOneWidget);
    expect(find.text('第 2 季'), findsOneWidget);
    expect(find.text('关于地狱的好消息'), findsOneWidget);
    expect(find.text('半循环'), findsOneWidget);

    // 切换到第 2 季。
    await tester.tap(find.text('第 2 季'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('你好，科贝尔女士'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    },
  );
}
