import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/platform/platform_capabilities.dart';
import 'core/router/app_router.dart';
import 'widgets/filmly_design.dart';

/// Root application widget.
///
/// 应用根入口：根据持久化的外观偏好注入暗夜影院 / 暖纸浅色双主题语义 Token。
class OpenFilmlyApp extends ConsumerWidget {
  const OpenFilmlyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pref = ref.watch(filmlyThemePreferenceProvider);
    final platformBrightness =
        MediaQuery.maybePlatformBrightnessOf(context) ?? Brightness.dark;
    final isDark = switch (pref) {
      FilmlyThemePreference.dark => true,
      FilmlyThemePreference.light => false,
      FilmlyThemePreference.system => platformBrightness == Brightness.dark,
    };
    FilmlyThemeTokens.active = isDark
        ? FilmlyThemeTokens.cinemaDark
        : FilmlyThemeTokens.editorialLight;

    return MaterialApp.router(
      title: 'Open Filmly',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _FilmlyScrollBehavior(),
      theme: buildFilmlyTheme(FilmlyThemeTokens.editorialLight),
      darkTheme: buildFilmlyTheme(FilmlyThemeTokens.cinemaDark),
      themeMode: pref.materialThemeMode,
      routerConfig: appRouter,
    );
  }
}

class _FilmlyScrollBehavior extends MaterialScrollBehavior {
  const _FilmlyScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return PlatformCapabilities.isDesktop
        ? const ClampingScrollPhysics()
        : const BouncingScrollPhysics();
  }
}
