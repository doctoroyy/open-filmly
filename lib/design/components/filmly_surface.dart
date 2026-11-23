import 'package:flutter/material.dart';

import '../filmly_tokens.dart';
import 'filmly_button.dart';

/// 自研表面卡片：统一双主题圆角、极细高光微描边与轻柔浮影。
class FilmlyCard extends StatelessWidget {
  const FilmlyCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.radius = 16,
    this.color,
    this.onTap,
    this.glowAccent = false,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final Color? color;
  final VoidCallback? onTap;
  final bool glowAccent;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final card = Container(
      margin: margin,
      padding: padding,
      decoration: glowAccent
          ? BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.alphaBlend(
                    t.accent.withValues(alpha: t.isDark ? 0.14 : 0.08),
                    t.surface1,
                  ),
                  t.surface1,
                ],
              ),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                color: t.accent.withValues(alpha: t.isDark ? 0.28 : 0.18),
                width: FilmlyThemeTokens.borderWidth,
              ),
              boxShadow: t.cardShadow,
            )
          : t.cardDecoration(radius: radius, color: color),
      child: child,
    );

    if (onTap == null) return card;
    return FilmlyTapScale(onTap: onTap, pressedScale: 0.985, child: card);
  }
}

/// 自研区块标题：简洁低饱和索引标题 + 可选右侧操作。
class FilmlySectionHeader extends StatelessWidget {
  const FilmlySectionHeader({
    super.key,
    required this.title,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(4, 0, 4, 8),
  });

  final String title;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                color: t.textMuted,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.35,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 自研分组容器：自动插入 `0.5px` 语义分隔线。
class FilmlySection extends StatelessWidget {
  const FilmlySection({
    super.key,
    required this.children,
    this.radius = 16,
    this.dividerIndent = 58,
  });

  final List<Widget> children;
  final double radius;
  final double dividerIndent;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: DecoratedBox(
        decoration: t.cardDecoration(radius: radius),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  thickness: 0.5,
                  indent: dividerIndent,
                  color: t.divider,
                ),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// 自研极简单色列表行：淘汰五颜六色系统方块，统一单色图标槽与清晰层次。
class FilmlyListTile extends StatefulWidget {
  const FilmlyListTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.badge,
    this.trailingText,
    this.trailing,
    this.onTap,
    this.accentIcon = false,
    this.showChevron = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? badge;
  final String? trailingText;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool accentIcon;
  final bool showChevron;

  @override
  State<FilmlyListTile> createState() => _FilmlyListTileState();
}

class _FilmlyListTileState extends State<FilmlyListTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final iconBg = widget.accentIcon ? t.iconPlateAccentBg : t.iconPlateBg;
    final iconFg = widget.accentIcon ? t.iconPlateAccentFg : t.iconPlateFg;

    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          color: _hovered && widget.onTap != null
              ? t.surface2.withValues(alpha: 0.55)
              : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(widget.icon, color: iconFg, size: 17),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            widget.title,
                            style: TextStyle(
                              color: t.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                              letterSpacing: -0.2,
                            ),
                          ),
                        ),
                        if (widget.badge != null) ...[
                          const SizedBox(width: 7),
                          widget.badge!,
                        ],
                      ],
                    ),
                    if (widget.subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        widget.subtitle!,
                        style: TextStyle(
                          color: t.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.trailing != null) ...[
                widget.trailing!,
              ] else ...[
                if (widget.trailingText != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      widget.trailingText!,
                      style: TextStyle(
                        color: t.textMuted,
                        fontSize: 13.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                if (widget.showChevron && widget.onTap != null)
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: t.textMuted,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
