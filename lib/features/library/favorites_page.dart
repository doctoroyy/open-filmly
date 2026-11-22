import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/image/filmly_image_cache.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../providers/data_providers.dart';
import '../../widgets/filmly_design.dart';
import '../../widgets/filmly_error_state.dart';
import '../../widgets/media_poster_card.dart';
import '../../widgets/responsive_media_grid.dart';

/// 我的收藏海报墙。
class FavoritesPage extends ConsumerWidget {
  const FavoritesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final async = ref.watch(favoritesProvider);

    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      body: SafeArea(
        bottom: !PlatformCapabilities.isIOS,
        child: Padding(
          padding: EdgeInsets.fromLTRB(hPad, isMobile ? 12 : 26, hPad, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FilmlyInlineHeader(
                leading: FilmlyIconButton(
                  icon: Icons.chevron_left_rounded,
                  size: isMobile ? 38 : 40,
                  radius: isMobile ? 19 : 12,
                  onTap: () =>
                      context.canPop() ? context.pop() : context.go('/'),
                ),
                title: '我的收藏',
                subtitle: async.asData?.value.isEmpty ?? true
                    ? '收藏喜欢的影片，方便随时回看。'
                    : '共 ${async.asData!.value.length} 部',
              ),
              SizedBox(height: isMobile ? 16 : 24),
              Expanded(
                child: async.when(
                  loading: () =>
                      const Center(child: FilmlyLoadingIndicator()),
                  error: (e, _) => FilmlyErrorState(
                    message: '加载失败：$e',
                    onRetry: () => ref.invalidate(favoritesProvider),
                  ),
                  data: (items) {
                    if (items.isEmpty) return _empty(context);
                    return ResponsiveMediaGrid(
                      spacing: isMobile ? 12 : 20,
                      targetItemWidth: isMobile ? 106 : 160,
                      minColumns: isMobile ? 3 : 2,
                      childAspectRatio: isMobile ? 0.54 : 0.56,
                      padding: EdgeInsets.only(
                        bottom: FilmlyMetrics.bottomScrollClearance(isMobile),
                      ),
                      physics: const BouncingScrollPhysics(),
                      shrinkWrap: false,
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final media = items[index];
                        final heroTag = FilmlyImageCache.posterHeroTag(
                          media.id,
                          scope: 'favorites',
                        );
                        return RepaintBoundary(
                          child: MediaPosterCard(
                            media: media,
                            heroTag: heroTag,
                            onTap: () => context.push(
                              mediaDetailLocation(media.id),
                              extra: heroTag,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: FilmlyPalette.card,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: FilmlyPalette.divider),
              boxShadow: FilmlyPalette.cardShadow,
            ),
            child: const Icon(
              Icons.favorite_border_rounded,
              size: 32,
              color: Color(0xFFFF3B30),
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            '还没有收藏',
            style: TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 19,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '在影片详情页点击 ♥ 即可收藏。',
            style: TextStyle(color: FilmlyPalette.textSecondary, fontSize: 13.5),
          ),
        ],
      ),
    );
  }
}
