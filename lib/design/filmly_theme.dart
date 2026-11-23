import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/platform/platform_capabilities.dart';
import '../data/models/app_config.dart';
import '../providers/data_providers.dart';
import 'filmly_tokens.dart';

/// Open Filmly 外观主题偏好：默认暗夜影院，支持暖纸浅色与跟随系统。
enum FilmlyThemePreference {
  dark('dark', '暗夜影院'),
  light('light', '暖纸浅色'),
  system('system', '跟随系统');

  const FilmlyThemePreference(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static FilmlyThemePreference fromStorage(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'light' => FilmlyThemePreference.light,
      'system' => FilmlyThemePreference.system,
      _ => FilmlyThemePreference.dark,
    };
  }

  ThemeMode get materialThemeMode => switch (this) {
    FilmlyThemePreference.dark => ThemeMode.dark,
    FilmlyThemePreference.light => ThemeMode.light,
    FilmlyThemePreference.system => ThemeMode.system,
  };
}

/// 实时监听持久化的主题偏好，配置尚未就绪时默认返回暗夜影院。
final filmlyThemePreferenceProvider = Provider<FilmlyThemePreference>((ref) {
  final mode = ref.watch(configProvider).asData?.value.themeMode;
  return FilmlyThemePreference.fromStorage(mode);
});

/// 切换并持久化主题偏好。
Future<void> setFilmlyThemePreference(
  WidgetRef ref,
  FilmlyThemePreference preference,
) async {
  final current =
      ref.read(configProvider).asData?.value ??
      await ref.read(configProvider.future).catchError((_) => const AppConfig());
  if (current.themeMode == preference.storageValue) return;
  await ref
      .read(configProvider.notifier)
      .save(current.copyWith(themeMode: preference.storageValue));
}

/// 根据给定 [tokens] 构造完整的 Material + Cupertino 自研主题数据。
ThemeData buildFilmlyTheme(FilmlyThemeTokens tokens) {
  final isDark = tokens.isDark;
  final colorScheme = isDark
      ? ColorScheme.dark(
          primary: tokens.primary,
          onPrimary: tokens.onPrimary,
          secondary: tokens.accent,
          onSecondary: tokens.onAccent,
          surface: tokens.surface1,
          onSurface: tokens.textPrimary,
          error: tokens.danger,
          onError: tokens.onAccent,
        )
      : ColorScheme.light(
          primary: tokens.primary,
          onPrimary: tokens.onPrimary,
          secondary: tokens.accent,
          onSecondary: tokens.onAccent,
          surface: tokens.surface1,
          onSurface: tokens.textPrimary,
          error: tokens.danger,
          onError: tokens.onAccent,
        );

  return ThemeData(
    brightness: tokens.brightness,
    useMaterial3: true,
    scaffoldBackgroundColor: tokens.canvas,
    canvasColor: tokens.canvas,
    colorScheme: colorScheme,
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: Colors.transparent,
    hoverColor: tokens.surface2.withValues(alpha: 0.55),
    focusColor: tokens.accentSoft,
    visualDensity: PlatformCapabilities.isDesktop
        ? VisualDensity.compact
        : VisualDensity.standard,
    dividerColor: tokens.divider,
    dividerTheme: DividerThemeData(
      color: tokens.divider,
      thickness: 0.5,
      space: 1,
    ),
    shadowColor: Colors.black.withValues(alpha: isDark ? 0.40 : 0.10),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: tokens.accent,
      selectionColor: tokens.accentSoft,
      selectionHandleColor: tokens.accent,
    ),
    cupertinoOverrideTheme: CupertinoThemeData(
      brightness: tokens.brightness,
      primaryColor: tokens.accent,
      scaffoldBackgroundColor: tokens.canvas,
      barBackgroundColor: tokens.canvas,
      textTheme: CupertinoTextThemeData(
        textStyle: TextStyle(
          color: tokens.textPrimary,
          fontSize: 14,
          fontWeight: FontWeight.w400,
        ),
        navTitleTextStyle: TextStyle(
          color: tokens.textPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.5,
        ),
      ),
    ),
    textTheme: TextTheme(
      headlineLarge: TextStyle(
        color: tokens.textPrimary,
        fontSize: 32,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.8,
      ),
      headlineMedium: TextStyle(
        color: tokens.textPrimary,
        fontSize: 24,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
      ),
      titleLarge: TextStyle(
        color: tokens.textPrimary,
        fontSize: 18,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
      ),
      bodyLarge: TextStyle(
        color: tokens.textPrimary,
        fontSize: 14,
        fontWeight: FontWeight.w400,
      ),
      bodyMedium: TextStyle(
        color: tokens.textSecondary,
        fontSize: 13,
        fontWeight: FontWeight.w400,
      ),
      labelLarge: TextStyle(
        color: tokens.textPrimary,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
      ),
    ),
    extensions: [tokens],
  );
}
