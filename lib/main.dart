import 'dart:async';
import 'dart:ui' as ui;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_skill/flutter_skill.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/platform/desktop_window.dart';
import 'core/platform/platform_capabilities.dart';
import 'core/platform/player_window.dart';
import 'features/player/player_app.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kDebugMode) {
    FlutterSkillBinding.ensureInitialized();
  }

  // 调大内存图片缓存（2000 张 / 300MB），配合按分档尺寸解码，避免列表与详情往返时封面被驱逐重新解码与淡入。
  final imageCache = PaintingBinding.instance.imageCache;
  imageCache.maximumSize = 2000;
  imageCache.maximumSizeBytes = 300 << 20;

  // Multi-window + window_manager are desktop-only. Calling them on iOS/Android
  // hangs the first frame (white screen) because those plugins have no mobile
  // engine wiring.
  if (PlatformCapabilities.isDesktop) {
    await _runDesktop(args);
    return;
  }

  // 手机端非播放页锁定竖屏（参考 iOS 网易爆米花），避免退出横屏播放器后卡在横屏。
  // iPad / 平板（shortestSide >= 600）保持自由旋转。
  final view = ui.PlatformDispatcher.instance.implicitView;
  if (view != null) {
    final logicalSize = view.physicalSize / view.devicePixelRatio;
    if (logicalSize.shortestSide < 600) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
    }
  }

  runApp(const ProviderScope(child: OpenFilmlyApp()));
}

Future<void> _runDesktop(List<String> args) async {
  // Same-process multi-window: each window has its own engine.
  final windowController = await WindowController.fromCurrentEngine();
  final businessId = PlayerWindowLauncher.businessIdFromArguments(
    windowController.arguments,
  );

  if (businessId == kPlayerWindowBusinessId) {
    final playerArgs = PlayerWindowLauncher.playerArgsFromArguments(
      windowController.arguments,
    );
    if (playerArgs == null || playerArgs.uri.isEmpty) {
      // Broken player window — close quietly.
      return;
    }

    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(1100, 640),
      minimumSize: Size(800, 480),
      center: true,
      backgroundColor: Colors.black,
      skipTaskbar: false,
      titleBarStyle: TitleBarStyle.hidden,
      windowButtonVisibility: true,
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.setTitle(playerArgs.title);
      await windowManager.setBackgroundColor(Colors.black);
      await windowManager.show();
      await windowManager.focus();
    });

    runApp(ProviderScope(child: OpenFilmlyPlayerApp(args: playerArgs)));
    return;
  }

  // Main library window.
  await DesktopWindow.initialize();
  runApp(const ProviderScope(child: OpenFilmlyApp()));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(DesktopWindow.afterFirstFrame());
  });
}
