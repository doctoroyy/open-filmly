import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../data/models/library_shelf.dart';
import '../../providers/data_providers.dart';
import '../../services/purchase/pro_entitlement_service.dart';
import '../../widgets/filmly_design.dart';
import '../purchase/ai_pro_paywall.dart';

/// 移动端「我的」页：采用 Open Filmly 极简单色组件库与双主题卡片，
/// 顶部展示品牌身份与实时媒体库统计，下方为单色分组导航列表。
class MePage extends ConsumerWidget {
  const MePage({super.key});

  static const _browse = <({LibraryShelf shelf, IconData icon})>[
    (shelf: LibraryShelf.anime, icon: Icons.animation_rounded),
    (shelf: LibraryShelf.variety, icon: Icons.live_tv_rounded),
    (shelf: LibraryShelf.concert, icon: Icons.music_note_rounded),
    (shelf: LibraryShelf.documentary, icon: Icons.menu_book_rounded),
    (shelf: LibraryShelf.other, icon: Icons.more_horiz_rounded),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.filmly;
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
          Text(
            '我的',
            style: TextStyle(
              color: t.textPrimary,
              fontSize: 30,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.9,
            ),
          ),
          const SizedBox(height: 16),
          // 品牌身份与实时媒体库统计卡片
          FilmlyCard(
            radius: 18,
            glowAccent: true,
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Row(
                  children: [
                    const FilmlyBrandIcon(size: 52, borderRadius: 14),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Open Filmly',
                            style: TextStyle(
                              color: t.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.4,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '私人智能影音库 · 无广告纯净观影',
                            style: TextStyle(
                              color: t.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilmlyCircleButton(
                      icon: Icons.tune_rounded,
                      size: 36,
                      iconSize: 18,
                      circle: false,
                      onTap: () => context.push('/config'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Divider(height: 1, thickness: 0.5, color: t.divider),
                const SizedBox(height: 14),
                Row(
                  children: [
                    _statCell(
                      context,
                      label: '电影',
                      value: movieCount,
                      onTap: () => context.push('/movies'),
                    ),
                    _statCell(
                      context,
                      label: '剧集',
                      value: tvCount,
                      onTap: () => context.push('/tv'),
                    ),
                    _statCell(
                      context,
                      label: '收藏',
                      value: favoriteCount,
                      onTap: () => context.push('/favorites'),
                    ),
                    _statCell(
                      context,
                      label: '文件源',
                      value: sourceCount,
                      onTap: () => context.go('/sources'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const FilmlySectionHeader(title: '影音与智能'),
          FilmlySection(
            children: [
              FilmlyListTile(
                icon: Icons.favorite_outline_rounded,
                title: '收藏',
                trailingText: favoriteCount > 0 ? '$favoriteCount' : null,
                onTap: () => context.push('/favorites'),
              ),
              FilmlyListTile(
                key: const Key('me_filmly_agent_entry'),
                icon: Icons.auto_awesome_outlined,
                accentIcon: true,
                title: 'Filmly Agent',
                subtitle: '找片、体检与媒体库整理',
                badge: FilmlyBadge(
                  key: const Key('me_filmly_agent_pro_badge'),
                  label: 'PRO',
                  accent: proEntitlement.isUnlocked,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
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
          const SizedBox(height: 22),
          const FilmlySectionHeader(title: '浏览分类'),
          FilmlySection(
            children: [
              for (final item in _browse)
                FilmlyListTile(
                  icon: item.icon,
                  title: item.shelf.label,
                  trailingText: (shelfCounts[item.shelf] ?? 0) > 0
                      ? '${shelfCounts[item.shelf]}'
                      : null,
                  onTap: () => context.push(_pathFor(item.shelf)),
                ),
            ],
          ),
          const SizedBox(height: 22),
          const FilmlySectionHeader(title: '应用'),
          FilmlySection(
            children: [
              FilmlyListTile(
                icon: Icons.settings_outlined,
                title: '设置',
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

  Widget _statCell(
    BuildContext context, {
    required String label,
    required int value,
    required VoidCallback onTap,
  }) {
    final t = context.filmly;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          children: [
            Text(
              '$value',
              style: TextStyle(
                color: t.textPrimary,
                fontSize: 19,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                color: t.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
