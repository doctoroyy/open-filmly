import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/platform/platform_capabilities.dart';

/// 共享视觉规范，参考 iOS 版网易爆米花（Filmly）× Apple 极简轻质感：
/// 通透冷调珍珠灰底色、纯白无硬框卡片、深墨黑主操作按钮与克制的 iOS 原生蓝重点点缀。
class FilmlyPalette {
  /// 主内容画布背景 —— 通透冷调珍珠灰，无需粗边框即可与纯白卡片自然拉开层次。
  static const background = Color(0xFFF2F3F7);

  /// 纯白浮层卡片背景（用于分组列表、信息面板、统计卡片）。
  static const card = Color(0xFFFFFFFF);

  /// 桌面端侧边栏透明底色，透出 macOS 原生毛玻璃效果。
  static const sidebar = Color(0x00000000);

  /// 次级填充色（胶囊按钮、输入框、轻底纹）。
  static const surface = Color(0xFFEEEEF3);
  static const surfaceStrong = Color(0xFFE5E6EC);

  /// 极细行内分隔线（配合 0.5px 线宽）。
  static const divider = Color(0xFFEAECEF);

  /// 极淡发丝线轮廓，仅用于白底浮层或必须界定边界的场景。
  static const borderSubtle = Color(0x10141519);

  /// 通用发丝线宽度。
  static const double cardBorderWidth = 0.5;

  /// iOS 原生蓝强调色 —— 进度条、选中态、文字链接、Switch 与 NativeGlassNavBar 联动。
  static const accent = Color(0xFF007AFF);

  /// 强调色浅底。
  static const accentSoft = Color(0x18007AFF);

  /// 影院暖橙点缀（品牌图标与精选高亮）。
  static const warmAccent = Color(0xFFFF6B35);

  /// 影院评分暖金色。
  static const ratingGold = Color(0xFFF5A623);

  /// 主操作按钮深墨黑（全端主按钮统一使用深墨黑实心，延续爆米花视觉层级）。
  static const primary = Color(0xFF141519);

  static const textPrimary = Color(0xFF141519);
  static const textSecondary = Color(0xFF5C606C);
  static const textMuted = Color(0xFF8E93A0);
  static const panelShadow = Color(0x14000000);

  /// 轻盈克制的卡片微影（去除厚重双层灰影）。
  static const List<BoxShadow> cardShadow = [
    BoxShadow(color: Color(0x06000000), blurRadius: 10, offset: Offset(0, 2)),
  ];

  /// 适用于 `#F2F3F7` 底色上的纯白分组卡片装饰：无外边框、无厚阴影，清爽通透。
  static BoxDecoration groupedCardDecoration({double radius = 16}) {
    return BoxDecoration(
      color: card,
      borderRadius: BorderRadius.circular(radius),
      boxShadow: cardShadow,
    );
  }

  /// 适用于悬浮输入栏、弹窗或顶栏浮层的轻轮廓装饰。
  static BoxDecoration floatingSurfaceDecoration({double radius = 18}) {
    return BoxDecoration(
      color: card,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderSubtle, width: cardBorderWidth),
      boxShadow: cardShadow,
    );
  }
}

/// 全局自适应加载指示器：iOS 使用原生 Cupertino 菊花，其余平台使用轻盈细线圆环。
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
    if (PlatformCapabilities.isIOS) {
      return CupertinoActivityIndicator(radius: radius, color: color);
    }
    return SizedBox(
      width: radius * 2,
      height: radius * 2,
      child: CircularProgressIndicator(
        strokeWidth: 2.5,
        color: color ?? FilmlyPalette.accent,
      ),
    );
  }
}

/// 跨端间距与安全区域度量，确保 iOS 悬浮毛玻璃导航栏不遮挡底部内容。
class FilmlyMetrics {
  static double pageHorizontalPadding(bool isMobile) => isMobile ? 16.0 : 28.0;

  /// iOS 下 `extendBody: true` 会让底部悬浮玻璃栏覆盖约 86pt，留足 112pt 余量。
  static double bottomScrollClearance(bool isMobile) =>
      isMobile ? 112.0 : 36.0;
}

/// 品牌图标微件：展示全新设计的 Open Filmly 图标，测试或资源缺失时优雅降级。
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
              colors: [Color(0xFF181E38), Color(0xFF28345E)],
            ),
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Icon(
            Icons.play_arrow_rounded,
            color: FilmlyPalette.ratingGold,
            size: size * 0.62,
          ),
        ),
      ),
    );
  }
}

/// 轻量触感缩放反馈容器，用于海报卡片、续播卡片与核心按钮，提升 iOS 手感。
class FilmlyTapScale extends StatefulWidget {
  const FilmlyTapScale({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.pressedScale = 0.96,
    this.enableHaptics = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double pressedScale;
  final bool enableHaptics;

  @override
  State<FilmlyTapScale> createState() => _FilmlyTapScaleState();
}

class _FilmlyTapScaleState extends State<FilmlyTapScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => _setPressed(true) : null,
      onTapUp: enabled ? (_) => _setPressed(false) : null,
      onTapCancel: enabled ? () => _setPressed(false) : null,
      onTap: widget.onTap == null
          ? null
          : () {
              if (widget.enableHaptics && PlatformCapabilities.isMobile) {
                HapticFeedback.lightImpact();
              }
              widget.onTap!();
            },
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              if (widget.enableHaptics && PlatformCapabilities.isMobile) {
                HapticFeedback.mediumImpact();
              }
              widget.onLongPress!();
            },
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

class FilmlyGlassPanel extends StatelessWidget {
  const FilmlyGlassPanel({
    super.key,
    required this.child,
    this.padding,
    this.borderRadius,
    this.color = FilmlyPalette.card,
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
  final Color color;
  final double blur;
  final List<BoxShadow>? boxShadow;
  final double? width;
  final double? height;
  final AlignmentGeometry? alignment;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? BorderRadius.circular(16);
    final isDesktop = PlatformCapabilities.isDesktop;
    return Container(
      width: width,
      height: height,
      margin: margin,
      alignment: alignment,
      padding: padding,
      decoration: BoxDecoration(
        color: color,
        borderRadius: radius,
        border: isDesktop
            ? Border.all(
                color: FilmlyPalette.borderSubtle,
                width: FilmlyPalette.cardBorderWidth,
              )
            : null,
        boxShadow: boxShadow ??
            (color == FilmlyPalette.card ? FilmlyPalette.cardShadow : null),
      ),
      child: child,
    );
  }
}

class FilmlyGlassButton extends StatefulWidget {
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
  State<FilmlyGlassButton> createState() => _FilmlyGlassButtonState();
}

class _FilmlyGlassButtonState extends State<FilmlyGlassButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    // 全端统一视觉层级：强调态深墨黑实心（爆米花主操作风格），普通态柔和浅灰无框填充，选中态淡蓝填充。
    final Color background;
    final Color foreground;
    if (widget.accent) {
      background = enabled
          ? (_hovered ? const Color(0xFF2C2D33) : FilmlyPalette.primary)
          : FilmlyPalette.surfaceStrong;
      foreground =
          widget.foregroundColor ??
          (enabled ? Colors.white : FilmlyPalette.textMuted);
    } else {
      background = widget.selected
          ? FilmlyPalette.accentSoft
          : (_hovered && enabled
                ? FilmlyPalette.surfaceStrong
                : FilmlyPalette.surface);
      foreground =
          widget.foregroundColor ??
          (!enabled
              ? FilmlyPalette.textMuted
              : widget.selected
              ? FilmlyPalette.accent
              : FilmlyPalette.textPrimary);
    }

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: FilmlyTapScale(
        onTap: widget.onTap,
        pressedScale: 0.97,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: widget.height,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(widget.radius),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.leading != null) ...[
                widget.leading!,
                const SizedBox(width: 10),
              ] else if (widget.icon != null) ...[
                Icon(widget.icon, size: 18, color: foreground),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  widget.label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: 10),
                widget.trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class FilmlyIconButton extends StatefulWidget {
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
  State<FilmlyIconButton> createState() => _FilmlyIconButtonState();
}

class _FilmlyIconButtonState extends State<FilmlyIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    if (PlatformCapabilities.isIOS) {
      return FilmlyTapScale(
        onTap: widget.onTap,
        pressedScale: 0.92,
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: const BoxDecoration(
            color: FilmlyPalette.card,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Color(0x0B000000),
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Icon(
            widget.icon,
            color: enabled
                ? FilmlyPalette.textPrimary
                : FilmlyPalette.textMuted,
            size: 20,
          ),
        ),
      );
    }
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: _hovered && enabled
                ? FilmlyPalette.surfaceStrong
                : FilmlyPalette.card,
            borderRadius: BorderRadius.circular(widget.radius),
            border: Border.all(
              color: FilmlyPalette.borderSubtle,
              width: FilmlyPalette.cardBorderWidth,
            ),
          ),
          child: Icon(
            widget.icon,
            color: enabled
                ? FilmlyPalette.textPrimary
                : FilmlyPalette.textMuted,
            size: 20,
          ),
        ),
      ),
    );
  }
}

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
                style: const TextStyle(
                  color: FilmlyPalette.textPrimary,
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
                  style: const TextStyle(
                    color: FilmlyPalette.textSecondary,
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
    final isDesktop = PlatformCapabilities.isDesktop;
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 13),
      decoration: BoxDecoration(
        color: FilmlyPalette.card,
        borderRadius: BorderRadius.circular(13),
        border: isDesktop
            ? Border.all(
                color: FilmlyPalette.borderSubtle,
                width: FilmlyPalette.cardBorderWidth,
              )
            : null,
        boxShadow: isDesktop ? null : FilmlyPalette.cardShadow,
      ),
      child: Row(
        children: [
          const Icon(
            Icons.search_rounded,
            color: FilmlyPalette.textMuted,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              textInputAction: TextInputAction.search,
              style: const TextStyle(
                color: FilmlyPalette.textPrimary,
                fontSize: 14.5,
                fontWeight: FontWeight.w400,
              ),
              decoration: InputDecoration(
                border: InputBorder.none,
                hintText: hintText,
                hintStyle: const TextStyle(
                  color: FilmlyPalette.textMuted,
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
                  color: FilmlyPalette.surfaceStrong,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.close_rounded,
                  size: 13,
                  color: FilmlyPalette.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
