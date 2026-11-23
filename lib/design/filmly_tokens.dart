import 'package:flutter/material.dart';

/// Open Filmly 自研双主题语义 Token 系统：
/// - 暗夜影院 · 胶片琥珀（[cinemaDark]，默认）
/// - 暖纸杂志 · 焦糖墨色（[editorialLight]）
@immutable
class FilmlyThemeTokens extends ThemeExtension<FilmlyThemeTokens> {
  const FilmlyThemeTokens({
    required this.brightness,
    required this.canvas,
    required this.surface1,
    required this.surface2,
    required this.surface3,
    required this.dockBackground,
    required this.dockBorder,
    required this.dockActiveFill,
    required this.dockActiveForeground,
    required this.dockInactiveForeground,
    required this.divider,
    required this.borderSubtle,
    required this.accent,
    required this.accentSoft,
    required this.onAccent,
    required this.primary,
    required this.onPrimary,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.iconPlateBg,
    required this.iconPlateFg,
    required this.iconPlateAccentBg,
    required this.iconPlateAccentFg,
    required this.success,
    required this.successSoft,
    required this.danger,
    required this.dangerSoft,
    required this.ratingGold,
  });

  final Brightness brightness;
  final Color canvas;
  final Color surface1;
  final Color surface2;
  final Color surface3;
  final Color dockBackground;
  final Color dockBorder;
  final Color dockActiveFill;
  final Color dockActiveForeground;
  final Color dockInactiveForeground;
  final Color divider;
  final Color borderSubtle;
  final Color accent;
  final Color accentSoft;
  final Color onAccent;
  final Color primary;
  final Color onPrimary;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color iconPlateBg;
  final Color iconPlateFg;
  final Color iconPlateAccentBg;
  final Color iconPlateAccentFg;
  final Color success;
  final Color successSoft;
  final Color danger;
  final Color dangerSoft;
  final Color ratingGold;

  bool get isDark => brightness == Brightness.dark;

  static const double borderWidth = 0.6;

  /// 全局最近一次构建激活的主题 Token，仅作无 BuildContext 兼容层的兜底引用。
  static FilmlyThemeTokens active = cinemaDark;

  /// 默认主题：暗夜影院 · 胶片琥珀（Cinema Obsidian & Warm Amber）。
  static const cinemaDark = FilmlyThemeTokens(
    brightness: Brightness.dark,
    canvas: Color(0xFF0A0B0E),
    surface1: Color(0xFF13151B),
    surface2: Color(0xFF1B1E26),
    surface3: Color(0xFF252934),
    dockBackground: Color(0xDF14161D),
    dockBorder: Color(0x28FFFFFF),
    dockActiveFill: Color(0x26E89B3C),
    dockActiveForeground: Color(0xFFF0A84B),
    dockInactiveForeground: Color(0xFF8A8780),
    divider: Color(0x18FFFFFF),
    borderSubtle: Color(0x1EFFFFFF),
    accent: Color(0xFFE89B3C),
    accentSoft: Color(0x24E89B3C),
    onAccent: Color(0xFF140E06),
    primary: Color(0xFFE89B3C),
    onPrimary: Color(0xFF140E06),
    textPrimary: Color(0xFFF3EFE8),
    textSecondary: Color(0xFFA09C94),
    textMuted: Color(0xFF68655F),
    iconPlateBg: Color(0xFF1E212B),
    iconPlateFg: Color(0xFFE6E1D7),
    iconPlateAccentBg: Color(0x24E89B3C),
    iconPlateAccentFg: Color(0xFFF0A84B),
    success: Color(0xFF5FB88C),
    successSoft: Color(0x205FB88C),
    danger: Color(0xFFE25D52),
    dangerSoft: Color(0x20E25D52),
    ratingGold: Color(0xFFF0A84B),
  );

  /// 浅色主题：暖纸杂志 · 焦糖墨色（Warm Editorial Ivory & Espresso）。
  static const editorialLight = FilmlyThemeTokens(
    brightness: Brightness.light,
    canvas: Color(0xFFF5F0E7),
    surface1: Color(0xFFFCF9F3),
    surface2: Color(0xFFEBE4D7),
    surface3: Color(0xFFE0D7C7),
    dockBackground: Color(0xEB1A1714),
    dockBorder: Color(0x26FFFFFF),
    dockActiveFill: Color(0x30D47144),
    dockActiveForeground: Color(0xFFF39C6B),
    dockInactiveForeground: Color(0xFF9F978D),
    divider: Color(0x1A1C1814),
    borderSubtle: Color(0x161C1814),
    accent: Color(0xFFC45B33),
    accentSoft: Color(0x1BC45B33),
    onAccent: Color(0xFFFFFDF9),
    primary: Color(0xFF1A1714),
    onPrimary: Color(0xFFFCF9F3),
    textPrimary: Color(0xFF1A1714),
    textSecondary: Color(0xFF635B52),
    textMuted: Color(0xFF948B80),
    iconPlateBg: Color(0xFFEFE9DD),
    iconPlateFg: Color(0xFF2B2621),
    iconPlateAccentBg: Color(0x1FC45B33),
    iconPlateAccentFg: Color(0xFFC45B33),
    success: Color(0xFF3E8C69),
    successSoft: Color(0x1A3E8C69),
    danger: Color(0xFFC94A3D),
    dangerSoft: Color(0x1AC94A3D),
    ratingGold: Color(0xFFC78626),
  );

  List<BoxShadow> get cardShadow => isDark
      ? const [
          BoxShadow(
            color: Color(0x3D000000),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ]
      : const [
          BoxShadow(
            color: Color(0x0D1A1714),
            blurRadius: 12,
            offset: Offset(0, 3),
          ),
        ];

  List<BoxShadow> get floatingShadow => isDark
      ? const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 28,
            offset: Offset(0, 10),
          ),
        ]
      : const [
          BoxShadow(
            color: Color(0x281A1714),
            blurRadius: 24,
            offset: Offset(0, 10),
          ),
        ];

  /// 卡片容器装饰：深色模式附带极细高光微边框以强化 obsidian 层级，浅色模式极轻轮廓+暖调微影。
  BoxDecoration cardDecoration({
    double radius = 16,
    Color? color,
    bool withBorder = true,
    bool withShadow = true,
  }) {
    return BoxDecoration(
      color: color ?? surface1,
      borderRadius: BorderRadius.circular(radius),
      border: withBorder
          ? Border.all(color: borderSubtle, width: borderWidth)
          : null,
      boxShadow: withShadow ? cardShadow : null,
    );
  }

  /// 悬浮输入栏、弹窗与独立浮层装饰。
  BoxDecoration floatingDecoration({
    double radius = 18,
    Color? color,
  }) {
    return BoxDecoration(
      color: color ?? surface1,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderSubtle, width: borderWidth),
      boxShadow: floatingShadow,
    );
  }

  /// 内嵌输入框或卡片内子区块装饰。
  BoxDecoration insetDecoration({
    double radius = 12,
    Color? color,
  }) {
    return BoxDecoration(
      color: color ?? surface2,
      borderRadius: BorderRadius.circular(radius),
    );
  }

  @override
  FilmlyThemeTokens copyWith({
    Brightness? brightness,
    Color? canvas,
    Color? surface1,
    Color? surface2,
    Color? surface3,
    Color? dockBackground,
    Color? dockBorder,
    Color? dockActiveFill,
    Color? dockActiveForeground,
    Color? dockInactiveForeground,
    Color? divider,
    Color? borderSubtle,
    Color? accent,
    Color? accentSoft,
    Color? onAccent,
    Color? primary,
    Color? onPrimary,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? iconPlateBg,
    Color? iconPlateFg,
    Color? iconPlateAccentBg,
    Color? iconPlateAccentFg,
    Color? success,
    Color? successSoft,
    Color? danger,
    Color? dangerSoft,
    Color? ratingGold,
  }) {
    return FilmlyThemeTokens(
      brightness: brightness ?? this.brightness,
      canvas: canvas ?? this.canvas,
      surface1: surface1 ?? this.surface1,
      surface2: surface2 ?? this.surface2,
      surface3: surface3 ?? this.surface3,
      dockBackground: dockBackground ?? this.dockBackground,
      dockBorder: dockBorder ?? this.dockBorder,
      dockActiveFill: dockActiveFill ?? this.dockActiveFill,
      dockActiveForeground: dockActiveForeground ?? this.dockActiveForeground,
      dockInactiveForeground:
          dockInactiveForeground ?? this.dockInactiveForeground,
      divider: divider ?? this.divider,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      onAccent: onAccent ?? this.onAccent,
      primary: primary ?? this.primary,
      onPrimary: onPrimary ?? this.onPrimary,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      iconPlateBg: iconPlateBg ?? this.iconPlateBg,
      iconPlateFg: iconPlateFg ?? this.iconPlateFg,
      iconPlateAccentBg: iconPlateAccentBg ?? this.iconPlateAccentBg,
      iconPlateAccentFg: iconPlateAccentFg ?? this.iconPlateAccentFg,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      ratingGold: ratingGold ?? this.ratingGold,
    );
  }

  @override
  FilmlyThemeTokens lerp(ThemeExtension<FilmlyThemeTokens>? other, double t) {
    if (other is! FilmlyThemeTokens) return this;
    return FilmlyThemeTokens(
      brightness: t < 0.5 ? brightness : other.brightness,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface1: Color.lerp(surface1, other.surface1, t)!,
      surface2: Color.lerp(surface2, other.surface2, t)!,
      surface3: Color.lerp(surface3, other.surface3, t)!,
      dockBackground: Color.lerp(dockBackground, other.dockBackground, t)!,
      dockBorder: Color.lerp(dockBorder, other.dockBorder, t)!,
      dockActiveFill: Color.lerp(dockActiveFill, other.dockActiveFill, t)!,
      dockActiveForeground: Color.lerp(
        dockActiveForeground,
        other.dockActiveForeground,
        t,
      )!,
      dockInactiveForeground: Color.lerp(
        dockInactiveForeground,
        other.dockInactiveForeground,
        t,
      )!,
      divider: Color.lerp(divider, other.divider, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      iconPlateBg: Color.lerp(iconPlateBg, other.iconPlateBg, t)!,
      iconPlateFg: Color.lerp(iconPlateFg, other.iconPlateFg, t)!,
      iconPlateAccentBg: Color.lerp(
        iconPlateAccentBg,
        other.iconPlateAccentBg,
        t,
      )!,
      iconPlateAccentFg: Color.lerp(
        iconPlateAccentFg,
        other.iconPlateAccentFg,
        t,
      )!,
      success: Color.lerp(success, other.success, t)!,
      successSoft: Color.lerp(successSoft, other.successSoft, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      ratingGold: Color.lerp(ratingGold, other.ratingGold, t)!,
    );
  }
}

/// 语义主题访问扩展：优先读取 `ThemeExtension<FilmlyThemeTokens>`，裸测环境下按亮度安全回退。
extension FilmlyThemeContext on BuildContext {
  FilmlyThemeTokens get filmly {
    final theme = Theme.of(this);
    final ext = theme.extension<FilmlyThemeTokens>();
    if (ext != null) return ext;
    return theme.brightness == Brightness.light
        ? FilmlyThemeTokens.editorialLight
        : FilmlyThemeTokens.cinemaDark;
  }
}
