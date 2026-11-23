import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../core/platform/platform_capabilities.dart';
import '../design/filmly_ui.dart';

export '../design/filmly_ui.dart';

/// 兼容旧引用的常量色板（映射至暗夜影院默认基准色），新组件请优先使用 `context.filmly`。
class FilmlyPalette {
  static const background = Color(0xFF0A0B0E);
  static const card = Color(0xFF13151B);
  static const sidebar = Color(0x00000000);
  static const surface = Color(0xFF1B1E26);
  static const surfaceStrong = Color(0xFF252934);
  static const divider = Color(0x18FFFFFF);
  static const borderSubtle = Color(0x1EFFFFFF);
  static const double cardBorderWidth = FilmlyThemeTokens.borderWidth;
  static const accent = Color(0xFFE89B3C);
  static const accentSoft = Color(0x24E89B3C);
  static const warmAccent = Color(0xFFE89B3C);
  static const ratingGold = Color(0xFFF0A84B);
  static const primary = Color(0xFFE89B3C);
  static const textPrimary = Color(0xFFF3EFE8);
  static const textSecondary = Color(0xFFA09C94);
  static const textMuted = Color(0xFF68655F);
  static const panelShadow = Color(0x3D000000);

  static const List<BoxShadow> cardShadow = [
    BoxShadow(color: Color(0x3D000000), blurRadius: 16, offset: Offset(0, 6)),
  ];

  static BoxDecoration groupedCardDecoration({double radius = 16}) {
    return FilmlyThemeTokens.active.cardDecoration(radius: radius);
  }

  static BoxDecoration floatingSurfaceDecoration({double radius = 18}) {
    return FilmlyThemeTokens.active.floatingDecoration(radius: radius);
  }
}

/// 全局自适应加载指示器：iOS 使用原生 Cupertino 指示器，其余平台使用品牌强调色细线圆环。
class FilmlyLoadingIndicator extends StatelessWidget {
  const FilmlyLoadingIndicator({
    super.key,
    this.radius = 12,
    this.color,
  });

  final double radius;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    if (PlatformCapabilities.isIOS) {
      return CupertinoActivityIndicator(
        radius: radius,
        color: color ?? t.textSecondary,
      );
    }
    return SizedBox(
      width: radius * 2,
      height: radius * 2,
      child: CircularProgressIndicator(
        strokeWidth: 2.5,
        color: color ?? t.accent,
      ),
    );
  }
}

/// 跨端间距与安全区域度量，确保悬浮磨砂底栏不遮挡页面底部内容。
class FilmlyMetrics {
  static double pageHorizontalPadding(bool isMobile) => isMobile ? 16.0 : 28.0;

  static double bottomScrollClearance(bool isMobile) =>
      isMobile ? 112.0 : 36.0;
}

/// 品牌图标微件：资源缺失时使用影院暗夜微渐变回退图标。
class FilmlyBrandIcon extends StatelessWidget {
  const FilmlyBrandIcon({
    super.key,
    this.size = 28,
    this.borderRadius,
  });

  final double size;
  final double? borderRadius;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final radius = borderRadius ?? (size * 0.24);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.asset(
        'assets/app_icon.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF171A24), Color(0xFF282D3C)],
            ),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: t.accent.withValues(alpha: 0.3),
              width: 0.8,
            ),
          ),
          child: Icon(
            Icons.play_arrow_rounded,
            color: t.ratingGold,
            size: size * 0.62,
          ),
        ),
      ),
    );
  }
}

/// 自研表面容器面板：根据当前激活主题动态呈现层次、微边框与投影。
class FilmlyGlassPanel extends StatelessWidget {
  const FilmlyGlassPanel({
    super.key,
    required this.child,
    this.padding,
    this.borderRadius,
    this.color,
    this.blur = 22,
    this.boxShadow,
    this.width,
    this.height,
    this.alignment,
    this.margin,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final Color? color;
  final double blur;
  final List<BoxShadow>? boxShadow;
  final double? width;
  final double? height;
  final AlignmentGeometry? alignment;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final radius = borderRadius ?? BorderRadius.circular(16);
    final bg = color ?? t.surface1;
    final isPrimarySurface = color == null || color == t.surface1;
    return Container(
      width: width,
      height: height,
      margin: margin,
      alignment: alignment,
      padding: padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: radius,
        border: Border.all(
          color: t.borderSubtle,
          width: FilmlyThemeTokens.borderWidth,
        ),
        boxShadow: boxShadow ?? (isPrimarySurface ? t.cardShadow : null),
      ),
      child: child,
    );
  }
}

/// 语义按钮包装器：保持既有构造参数同时全面接管自研 [FilmlyButton] 视觉规范。
class FilmlyGlassButton extends StatelessWidget {
  const FilmlyGlassButton({
    super.key,
    required this.label,
    this.icon,
    this.leading,
    this.trailing,
    this.onTap,
    this.accent = false,
    this.selected = false,
    this.height = 44,
    this.radius = 12,
    this.padding = const EdgeInsets.symmetric(horizontal: 18),
    this.foregroundColor,
  });

  final String label;
  final IconData? icon;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool accent;
  final bool selected;
  final double height;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    return FilmlyButton(
      label: label,
      variant: accent
          ? FilmlyButtonVariant.primary
          : FilmlyButtonVariant.secondary,
      selected: !accent && selected,
      icon: icon,
      leading: leading,
      trailing: trailing,
      onTap: onTap,
      height: height,
      radius: radius,
      padding: padding,
      foregroundColor: foregroundColor,
    );
  }
}

/// 顶栏及工具操作单色图标按钮。
class FilmlyIconButton extends StatelessWidget {
  const FilmlyIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.size = 40,
    this.radius = 12,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return FilmlyCircleButton(
      icon: icon,
      onTap: onTap,
      size: size,
      circle: PlatformCapabilities.isIOS,
    );
  }
}

/// 内联标题组件：走双主题排版语义色。
class FilmlyInlineHeader extends StatelessWidget {
  const FilmlyInlineHeader({
    super.key,
    required this.title,
    this.subtitle = '',
    this.leading,
    this.trailing,
  });

  final String title;
  final String subtitle;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (leading != null) ...[leading!, const SizedBox(width: 12)],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: t.textPrimary,
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                  height: 1.15,
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: t.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w400,
                    height: 1.35,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 12), trailing!],
      ],
    );
  }
}

/// 自研搜索输入框，适配暗夜影院与暖纸浅色双主题。
class FilmlySearchField extends StatelessWidget {
  const FilmlySearchField({
    super.key,
    required this.controller,
    required this.hintText,
    required this.onChanged,
    required this.value,
    this.focusNode,
  });

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onChanged;
  final String value;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final isDesktop = PlatformCapabilities.isDesktop;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: t.surface1,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: t.borderSubtle,
          width: FilmlyThemeTokens.borderWidth,
        ),
        boxShadow: isDesktop ? null : t.cardShadow,
      ),
      child: Row(
        children: [
          Icon(
            Icons.search_rounded,
            color: t.textMuted,
            size: 18,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              textInputAction: TextInputAction.search,
              cursorColor: t.accent,
              style: TextStyle(
                color: t.textPrimary,
                fontSize: 14.5,
                fontWeight: FontWeight.w400,
              ),
              decoration: InputDecoration(
                border: InputBorder.none,
                hintText: hintText,
                hintStyle: TextStyle(
                  color: t.textMuted,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w400,
                ),
                isCollapsed: true,
              ),
            ),
          ),
          if (value.isNotEmpty)
            GestureDetector(
              onTap: () {
                controller.clear();
                onChanged('');
              },
              child: Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: t.surface3,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  Icons.close_rounded,
                  size: 13,
                  color: t.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
