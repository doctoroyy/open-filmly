import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/platform/platform_capabilities.dart';
import '../filmly_tokens.dart';

/// 轻量触感缩放反馈容器，用于海报卡片、续播卡片与核心按钮。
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

/// 自研按钮层级变体。
enum FilmlyButtonVariant { primary, accent, secondary, ghost, danger }

/// 自研交互按钮：彻底替代系统原生/Material 默认按钮，全部走语义 Token。
class FilmlyButton extends StatefulWidget {
  const FilmlyButton({
    super.key,
    required this.label,
    this.variant = FilmlyButtonVariant.secondary,
    this.icon,
    this.leading,
    this.trailing,
    this.onTap,
    this.selected = false,
    this.expanded = false,
    this.loading = false,
    this.height = 44,
    this.radius = 12,
    this.padding = const EdgeInsets.symmetric(horizontal: 18),
    this.foregroundColor,
  });

  final String label;
  final FilmlyButtonVariant variant;
  final IconData? icon;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool selected;
  final bool expanded;
  final bool loading;
  final double height;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? foregroundColor;

  @override
  State<FilmlyButton> createState() => _FilmlyButtonState();
}

class _FilmlyButtonState extends State<FilmlyButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final enabled = widget.onTap != null && !widget.loading;

    final Color bg;
    final Color fg;
    Border? border;

    switch (widget.variant) {
      case FilmlyButtonVariant.primary:
        bg = enabled
            ? (_hovered ? t.primary.withValues(alpha: 0.88) : t.primary)
            : t.surface3;
        fg = widget.foregroundColor ?? (enabled ? t.onPrimary : t.textMuted);
        break;
      case FilmlyButtonVariant.accent:
        bg = enabled
            ? (_hovered ? t.accent.withValues(alpha: 0.88) : t.accent)
            : t.surface3;
        fg = widget.foregroundColor ?? (enabled ? t.onAccent : t.textMuted);
        break;
      case FilmlyButtonVariant.secondary:
        if (widget.selected) {
          bg = t.accentSoft;
          fg = widget.foregroundColor ?? t.accent;
          border = Border.all(
            color: t.accent.withValues(alpha: 0.45),
            width: FilmlyThemeTokens.borderWidth,
          );
        } else {
          bg = _hovered && enabled ? t.surface3 : t.surface2;
          fg = widget.foregroundColor ??
              (enabled ? t.textPrimary : t.textMuted);
          border = Border.all(
            color: t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
          );
        }
        break;
      case FilmlyButtonVariant.ghost:
        bg = _hovered && enabled ? t.surface2 : Colors.transparent;
        fg = widget.foregroundColor ??
            (enabled ? t.textSecondary : t.textMuted);
        break;
      case FilmlyButtonVariant.danger:
        bg = enabled
            ? (_hovered ? t.dangerSoft.withValues(alpha: 0.3) : t.dangerSoft)
            : t.surface3;
        fg = widget.foregroundColor ?? (enabled ? t.danger : t.textMuted);
        border = Border.all(
          color: t.danger.withValues(alpha: 0.35),
          width: FilmlyThemeTokens.borderWidth,
        );
        break;
    }

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: FilmlyTapScale(
        onTap: enabled ? widget.onTap : null,
        pressedScale: 0.97,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: widget.height,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(widget.radius),
            border: border,
          ),
          child: Row(
            mainAxisSize: widget.expanded ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.loading) ...[
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: fg,
                  ),
                ),
                const SizedBox(width: 8),
              ] else if (widget.leading != null) ...[
                widget.leading!,
                const SizedBox(width: 9),
              ] else if (widget.icon != null) ...[
                Icon(widget.icon, size: 18, color: fg),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: 8),
                widget.trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 单色工具圆角/圆形按钮，用于顶栏与轻操作入口。
class FilmlyCircleButton extends StatefulWidget {
  const FilmlyCircleButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.size = 38,
    this.iconSize = 19,
    this.circle,
    this.accent = false,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final bool? circle;
  final bool accent;

  @override
  State<FilmlyCircleButton> createState() => _FilmlyCircleButtonState();
}

class _FilmlyCircleButtonState extends State<FilmlyCircleButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final enabled = widget.onTap != null;
    final isCircle = widget.circle ?? PlatformCapabilities.isMobile;
    final bg = widget.accent
        ? t.accentSoft
        : (_hovered && enabled ? t.surface3 : t.surface1);
    final fg = widget.accent
        ? t.accent
        : (enabled ? t.textPrimary : t.textMuted);

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: FilmlyTapScale(
        onTap: widget.onTap,
        pressedScale: 0.92,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: bg,
            shape: isCircle ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: isCircle ? null : BorderRadius.circular(11),
            border: Border.all(
              color: widget.accent
                  ? t.accent.withValues(alpha: 0.35)
                  : t.borderSubtle,
              width: FilmlyThemeTokens.borderWidth,
            ),
            boxShadow: t.cardShadow,
          ),
          child: Icon(widget.icon, color: fg, size: widget.iconSize),
        ),
      ),
    );
  }
}
