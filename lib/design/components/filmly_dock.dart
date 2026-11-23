import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../filmly_tokens.dart';

/// 悬浮导航栏条目描述。
class FilmlyDockItem {
  const FilmlyDockItem({
    required this.label,
    required this.icon,
    required this.activeIcon,
    required this.path,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
  final String path;
}

/// Open Filmly 自研悬浮磨砂胶囊底栏：完全替代系统原生 TabBar，双主题自适应。
class FilmlyFloatingDock extends StatelessWidget {
  const FilmlyFloatingDock({
    super.key,
    required this.selectedIndex,
    required this.onSelect,
    this.items = defaultItems,
  });

  static const List<FilmlyDockItem> defaultItems = [
    FilmlyDockItem(
      label: '媒体库',
      icon: Icons.play_circle_outline_rounded,
      activeIcon: Icons.play_circle_rounded,
      path: '/',
    ),
    FilmlyDockItem(
      label: '资源',
      icon: Icons.folder_outlined,
      activeIcon: Icons.folder_rounded,
      path: '/sources',
    ),
    FilmlyDockItem(
      label: '搜索',
      icon: Icons.search_rounded,
      activeIcon: Icons.search_rounded,
      path: '/search',
    ),
    FilmlyDockItem(
      label: '我的',
      icon: Icons.person_outline_rounded,
      activeIcon: Icons.person_rounded,
      path: '/me',
    ),
  ];

  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final List<FilmlyDockItem> items;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
        child: Container(
          height: 62,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(31),
            boxShadow: t.floatingShadow,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(31),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: t.dockBackground,
                  borderRadius: BorderRadius.circular(31),
                  border: Border.all(color: t.dockBorder, width: 0.75),
                ),
                child: Row(
                  children: [
                    for (var i = 0; i < items.length; i++)
                      Expanded(
                        child: _DockTabButton(
                          key: Key('dock_tab_$i'),
                          item: items[i],
                          active: i == selectedIndex,
                          tokens: t,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            onSelect(i);
                          },
                        ),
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

class _DockTabButton extends StatefulWidget {
  const _DockTabButton({
    super.key,
    required this.item,
    required this.active,
    required this.tokens,
    required this.onTap,
  });

  final FilmlyDockItem item;
  final bool active;
  final FilmlyThemeTokens tokens;
  final VoidCallback onTap;

  @override
  State<_DockTabButton> createState() => _DockTabButtonState();
}

class _DockTabButtonState extends State<_DockTabButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final fg = widget.active
        ? widget.tokens.dockActiveForeground
        : widget.tokens.dockInactiveForeground;

    return Semantics(
      selected: widget.active,
      button: true,
      label: widget.item.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.93 : 1.0,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
            decoration: BoxDecoration(
              color: widget.active
                  ? widget.tokens.dockActiveFill
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(25),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  widget.active ? widget.item.activeIcon : widget.item.icon,
                  size: 20,
                  color: fg,
                ),
                const SizedBox(height: 2),
                Text(
                  widget.item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontSize: 10.5,
                    fontWeight: widget.active
                        ? FontWeight.w700
                        : FontWeight.w500,
                    letterSpacing: -0.1,
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
