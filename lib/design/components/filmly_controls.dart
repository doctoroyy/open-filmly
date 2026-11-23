import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/platform/platform_capabilities.dart';
import '../filmly_tokens.dart';
import 'filmly_button.dart';

/// 自研胶片胶囊开关：彻底替代系统原生绿/蓝 Switch.adaptive。
class FilmlySwitch extends StatelessWidget {
  const FilmlySwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final enabled = onChanged != null;
    final trackColor = value ? t.accent : t.surface3;
    final thumbColor = value
        ? t.onAccent
        : (t.isDark ? t.textPrimary : Colors.white);

    return Semantics(
      toggled: value,
      enabled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled
            ? () {
                if (PlatformCapabilities.isMobile) {
                  HapticFeedback.selectionClick();
                }
                onChanged!(!value);
              }
            : null,
        child: Opacity(
          opacity: enabled ? 1.0 : 0.55,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            width: 46,
            height: 26,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: trackColor,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: value
                    ? t.accent.withValues(alpha: 0.4)
                    : t.borderSubtle,
                width: FilmlyThemeTokens.borderWidth,
              ),
            ),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment:
                  value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: thumbColor,
                  shape: BoxShape.circle,
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x30000000),
                      blurRadius: 4,
                      offset: Offset(0, 1.5),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 带标题、副标题与自研开关的设置行，支持点击整行触发并可透传测试 Key。
class FilmlySwitchTile extends StatelessWidget {
  const FilmlySwitchTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
    this.accentIcon = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool accentIcon;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final enabled = onChanged != null;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: enabled
          ? () {
              if (PlatformCapabilities.isMobile) {
                HapticFeedback.selectionClick();
              }
              onChanged!(!value);
            }
          : null,
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            if (icon != null) ...[
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: accentIcon ? t.iconPlateAccentBg : t.iconPlateBg,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  icon,
                  color: accentIcon ? t.iconPlateAccentFg : t.iconPlateFg,
                  size: 17,
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: t.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: t.textMuted,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 14),
            FilmlySwitch(value: value, onChanged: onChanged),
          ],
        ),
      ),
    );
  }
}

/// 分段选择器选项描述。
class FilmlySegmentOption<T> {
  const FilmlySegmentOption({
    required this.value,
    required this.label,
    this.itemKey,
    this.icon,
  });

  final T value;
  final String label;
  final Key? itemKey;
  final IconData? icon;
}

/// 自研滑块分段选择器，用于外观主题、筛选等切换。
class FilmlySegmentedControl<T> extends StatelessWidget {
  const FilmlySegmentedControl({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<FilmlySegmentOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          for (final opt in options)
            Expanded(
              child: GestureDetector(
                key: opt.itemKey,
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (PlatformCapabilities.isMobile) {
                    HapticFeedback.selectionClick();
                  }
                  onChanged(opt.value);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: opt.value == value
                        ? t.surface1
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    border: opt.value == value
                        ? Border.all(
                            color: t.borderSubtle,
                            width: FilmlyThemeTokens.borderWidth,
                          )
                        : null,
                    boxShadow: opt.value == value ? t.cardShadow : null,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (opt.icon != null) ...[
                        Icon(
                          opt.icon,
                          size: 14,
                          color: opt.value == value
                              ? t.accent
                              : t.textMuted,
                        ),
                        const SizedBox(width: 5),
                      ],
                      Flexible(
                        child: Text(
                          opt.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: opt.value == value
                                ? t.textPrimary
                                : t.textSecondary,
                            fontSize: 12.5,
                            fontWeight: opt.value == value
                                ? FontWeight.w700
                                : FontWeight.w500,
                            letterSpacing: -0.1,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 自研单色胶囊标签（支持数字徽标与选中态）。
class FilmlyChip extends StatelessWidget {
  const FilmlyChip({
    super.key,
    required this.label,
    this.count,
    this.icon,
    this.selected = false,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
  });

  final String label;
  final int? count;
  final IconData? icon;
  final bool selected;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final bg = selected ? t.primary : t.surface1;
    final fg = selected ? t.onPrimary : t.textPrimary;
    final sub = selected ? t.onPrimary.withValues(alpha: 0.72) : t.textMuted;

    final body = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: selected ? t.primary : t.borderSubtle,
          width: FilmlyThemeTokens.borderWidth,
        ),
        boxShadow: t.cardShadow,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 15, color: selected ? t.onPrimary : t.textSecondary),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 13,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              letterSpacing: -0.1,
            ),
          ),
          if (count != null && count! > 0) ...[
            const SizedBox(width: 5),
            Text(
              '$count',
              style: TextStyle(
                color: sub,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );

    if (onTap == null) return body;
    return FilmlyTapScale(onTap: onTap, pressedScale: 0.95, child: body);
  }
}

/// 自研状态徽标，用于 PRO 标识、当前激活态与轻量标注。
class FilmlyBadge extends StatelessWidget {
  const FilmlyBadge({
    super.key,
    required this.label,
    this.accent = false,
    this.icon,
    this.padding = const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
  });

  final String label;
  final bool accent;
  final IconData? icon;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final bg = accent ? t.accentSoft : t.surface2;
    final fg = accent ? t.accent : t.textSecondary;

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: accent
              ? t.accent.withValues(alpha: 0.30)
              : t.borderSubtle,
          width: FilmlyThemeTokens.borderWidth,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }
}

/// 自研内嵌输入框：统一双主题底纹、无生硬外框、品牌色光标。
class FilmlyTextField extends StatelessWidget {
  const FilmlyTextField({
    super.key,
    this.fieldKey,
    this.label,
    required this.controller,
    this.hintText,
    this.obscureText = false,
    this.maxLines = 1,
    this.minLines,
    this.keyboardType,
    this.trailing,
    this.onChanged,
  });

  final Key? fieldKey;
  final String? label;
  final TextEditingController controller;
  final String? hintText;
  final bool obscureText;
  final int? maxLines;
  final int? minLines;
  final TextInputType? keyboardType;
  final Widget? trailing;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final input = Container(
      decoration: t.insetDecoration(radius: 12),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: fieldKey,
              controller: controller,
              obscureText: obscureText,
              maxLines: obscureText ? 1 : maxLines,
              minLines: obscureText ? 1 : minLines,
              keyboardType: keyboardType,
              onChanged: onChanged,
              style: TextStyle(
                color: t.textPrimary,
                fontSize: 14,
                height: 1.4,
              ),
              cursorColor: t.accent,
              decoration: InputDecoration(
                border: InputBorder.none,
                hintText: hintText,
                hintStyle: TextStyle(
                  color: t.textMuted,
                  fontSize: 13.5,
                ),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 11),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );

    if (label == null || label!.isEmpty) return input;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label!,
          style: TextStyle(
            color: t.textSecondary,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        input,
      ],
    );
  }
}

/// 自研页面大标题头栏：支持返回圆键与右侧操作组。
class FilmlyPageHeader extends StatelessWidget {
  const FilmlyPageHeader({
    super.key,
    required this.title,
    this.subtitle = '',
    this.onBack,
    this.backKey,
    this.trailing,
  });

  final String title;
  final String subtitle;
  final VoidCallback? onBack;
  final Key? backKey;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (onBack != null) ...[
          FilmlyCircleButton(
            key: backKey,
            icon: Icons.chevron_left_rounded,
            size: 38,
            iconSize: 22,
            onTap: onBack,
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: t.textPrimary,
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.7,
                  height: 1.12,
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: t.textSecondary,
                    fontSize: 12.5,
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
