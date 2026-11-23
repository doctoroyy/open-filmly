import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../data/models/library_shelf.dart';
import '../../providers/data_providers.dart';
import '../../services/purchase/pro_entitlement_service.dart';
import '../../widgets/filmly_design.dart';
import '../purchase/ai_pro_paywall.dart';

/// 移动端「我的」页：参考 iOS 网易爆米花个人中心风格，
/// 顶部展示 Open Filmly 品牌与实时媒体库统计卡片，下方为纯白分组列表。
class MePage extends ConsumerWidget {
  const MePage({super.key});

  static const _browse = <({LibraryShelf shelf, IconData icon, Color tint})>[
    (
      shelf: LibraryShelf.anime,
      icon: Icons.animation_rounded,
      tint: Color(0xFFFF6B35),
    ),
    (
      shelf: LibraryShelf.variety,
      icon: Icons.live_tv_rounded,
      tint: Color(0xFFAF52DE),
    ),
    (
      shelf: LibraryShelf.concert,
      icon: Icons.music_note_rounded,
      tint: Color(0xFFFF2D55),
    ),
    (
      shelf: LibraryShelf.documentary,
      icon: Icons.menu_book_rounded,
      tint: Color(0xFF34C759),
    ),
    (
      shelf: LibraryShelf.other,
      icon: Icons.more_horiz_rounded,
      tint: Color(0xFF8E8E93),
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);

    final shelfCounts = ref.watch(
      libraryShelfCountsProvider.select(
        (a) => a.asData?.value ?? const <LibraryShelf, int>{},
      ),
    );
    final favoriteCount = ref.watch(
      favoritesProvider.select((a) => a.asData?.value.length ?? 0),
    );
    final sourceCount = ref.watch(
      configProvider.select(
        (a) =>
            a.asData?.value.resourceSources.where((s) => s.enabled).length ?? 0,
      ),
    );

    final movieCount = shelfCounts[LibraryShelf.movie] ?? 0;
    final tvCount = shelfCounts[LibraryShelf.tv] ?? 0;
    final proEntitlement = ref.watch(proEntitlementProvider);

    return SafeArea(
      bottom: !PlatformCapabilities.isIOS,
      child: ListView(
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          hPad,
          12,
          hPad,
          FilmlyMetrics.bottomScrollClearance(isMobile),
        ),
        children: [
          const Text(
            '我的',
            style: TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 30,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.9,
            ),
          ),
          const SizedBox(height: 16),
          // 品牌与实时媒体库统计卡片
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: FilmlyPalette.card,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: FilmlyPalette.divider),
              boxShadow: FilmlyPalette.cardShadow,
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    const FilmlyBrandIcon(size: 52, borderRadius: 14),
                    const SizedBox(width: 14),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Open Filmly',
                            style: TextStyle(
                              color: FilmlyPalette.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.4,
                            ),
                          ),
                          SizedBox(height: 3),
                          Text(
                            '私人智能影音库 · 无广告纯净观影',
                            style: TextStyle(
                              color: FilmlyPalette.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilmlyTapScale(
                      onTap: () => context.push('/config'),
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: FilmlyPalette.surface,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.settings_rounded,
                          color: FilmlyPalette.textSecondary,
                          size: 18,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Divider(height: 1, color: FilmlyPalette.divider),
                const SizedBox(height: 14),
                Row(
                  children: [
                    _statCell(
                      label: '电影',
                      value: movieCount,
                      onTap: () => context.push('/movies'),
                    ),
                    _statCell(
                      label: '剧集',
                      value: tvCount,
                      onTap: () => context.push('/tv'),
                    ),
                    _statCell(
                      label: '收藏',
                      value: favoriteCount,
                      onTap: () => context.push('/favorites'),
                    ),
                    _statCell(
                      label: '文件源',
                      value: sourceCount,
                      onTap: () => context.go('/sources'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          _sectionLabel('影音与智能'),
          _section(
            children: [
              _tile(
                context,
                icon: Icons.favorite_rounded,
                tint: const Color(0xFFFF3B30),
                label: '收藏',
                trailingText: favoriteCount > 0 ? '$favoriteCount' : null,
                onTap: () => context.push('/favorites'),
              ),
              _tile(
                context,
                key: const Key('me_filmly_agent_entry'),
                icon: Icons.auto_awesome_outlined,
                tint: FilmlyPalette.accent,
                label: 'Filmly Agent',
                subtitle: '找片、体检与媒体库整理',
                badge: Container(
                  key: const Key('me_filmly_agent_pro_badge'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: proEntitlement.isUnlocked
                        ? FilmlyPalette.accentSoft
                        : FilmlyPalette.surface,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: proEntitlement.isUnlocked
                          ? FilmlyPalette.accent.withValues(alpha: 0.25)
                          : FilmlyPalette.divider,
                    ),
                  ),
                  child: Text(
                    'PRO',
                    style: TextStyle(
                      color: proEntitlement.isUnlocked
                          ? FilmlyPalette.accent
                          : FilmlyPalette.textSecondary,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                trailingText: proEntitlement.isUnlocked ? '已解锁' : '需买断',
                onTap: () async {
                  // 未解锁 AI Pro 时先弹出一次性买断付费墙，解锁后再进入 Agent 工作台。
                  final unlocked =
                      ref.read(proEntitlementProvider).isUnlocked ||
                      await AiProPaywallSheet.show(context);
                  if (!unlocked || !context.mounted) return;
                  context.push('/agent');
                },
              ),
            ],
          ),
          const SizedBox(height: 20),
          _sectionLabel('浏览分类'),
          _section(
            children: [
              for (final item in _browse)
                _tile(
                  context,
                  icon: item.icon,
                  tint: item.tint,
                  label: item.shelf.label,
                  trailingText: (shelfCounts[item.shelf] ?? 0) > 0
                      ? '${shelfCounts[item.shelf]}'
                      : null,
                  onTap: () => context.push(_pathFor(item.shelf)),
                ),
            ],
          ),
          const SizedBox(height: 20),
          _sectionLabel('应用'),
          _section(
            children: [
              _tile(
                context,
                icon: Icons.settings_rounded,
                tint: const Color(0xFF636366),
                label: '设置',
                onTap: () => context.push('/config'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _pathFor(LibraryShelf shelf) => switch (shelf) {
    LibraryShelf.movie => '/movies',
    LibraryShelf.tv => '/tv',
    LibraryShelf.anime => '/anime',
    LibraryShelf.variety => '/variety',
    LibraryShelf.concert => '/concert',
    LibraryShelf.documentary => '/documentary',
    LibraryShelf.other => '/other',
  };

  Widget _statCell({
    required String label,
    required int value,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          children: [
            Text(
              '$value',
              style: const TextStyle(
                color: FilmlyPalette.textPrimary,
                fontSize: 19,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: const TextStyle(
                color: FilmlyPalette.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 6, bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          color: FilmlyPalette.textMuted,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _section({required List<Widget> children}) {
    final separated = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        separated.add(
          const Divider(
            height: 1,
            indent: 58,
            endIndent: 16,
            color: FilmlyPalette.divider,
          ),
        );
      }
      separated.add(children[i]);
    }
    return Container(
      decoration: BoxDecoration(
        color: FilmlyPalette.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: FilmlyPalette.divider),
        boxShadow: FilmlyPalette.cardShadow,
      ),
      child: Column(children: separated),
    );
  }

  Widget _tile(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required Color tint,
    required String label,
    String? subtitle,
    Widget? badge,
    String? trailingText,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, color: tint, size: 18),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: FilmlyPalette.textPrimary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (badge != null) ...[
                        const SizedBox(width: 7),
                        badge,
                      ],
                    ],
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailingText != null) ...[
              Text(
                trailingText,
                style: const TextStyle(
                  color: FilmlyPalette.textMuted,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 4),
            ],
            const Icon(
              Icons.chevron_right_rounded,
              color: FilmlyPalette.textMuted,
              size: 19,
            ),
          ],
        ),
      ),
    );
  }
}
