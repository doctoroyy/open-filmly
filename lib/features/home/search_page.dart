import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/formatters/rating_formatter.dart';
import '../../core/image/filmly_image_cache.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../data/models/media.dart';
import '../../providers/data_providers.dart';
import '../../widgets/filmly_design.dart';
import '../../widgets/media_poster_card.dart';

/// 移动端独立搜索页：参考 iOS 网易爆米花，空态展示快捷分类与最近入库推荐，
/// 搜索态展示带 2:3 缩略海报与评分标签的清晰结果列表。
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _openMedia(Media media, {String? heroTag}) {
    _focusNode.unfocus();
    context.push(mediaDetailLocation(media.id), extra: heroTag);
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final trimmed = _query.trim();
    final results = trimmed.isEmpty
        ? const <Media>[]
        : ref.watch(
            mediaSearchProvider(trimmed).select(
              (a) => a.asData?.value ?? const <Media>[],
            ),
          );
    final recent = trimmed.isEmpty
        ? ref.watch(
            recentMediaProvider.select(
              (a) => a.asData?.value ?? const <Media>[],
            ),
          )
        : const <Media>[];

    return SafeArea(
      bottom: !PlatformCapabilities.isIOS,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 10),
            child: const Text(
              '搜索',
              style: TextStyle(
                color: FilmlyPalette.textPrimary,
                fontSize: 30,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.9,
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
            child: FilmlySearchField(
              controller: _controller,
              focusNode: _focusNode,
              hintText: '搜索影片、剧集、演员或简介…',
              value: _query,
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: trimmed.isEmpty
                ? _emptyBrowse(context, recent, hPad, isMobile)
                : results.isEmpty
                ? _noResults(trimmed)
                : _resultsList(results, hPad, isMobile),
          ),
        ],
      ),
    );
  }

  Widget _emptyBrowse(
    BuildContext context,
    List<Media> recent,
    double hPad,
    bool isMobile,
  ) {
    const shortcuts = <({String label, String path, IconData icon, Color tint})>[
      (
        label: '电影',
        path: '/movies',
        icon: Icons.movie_rounded,
        tint: Color(0xFF007AFF),
      ),
      (
        label: '电视剧',
        path: '/tv',
        icon: Icons.tv_rounded,
        tint: Color(0xFF5856D6),
      ),
      (
        label: '动漫',
        path: '/anime',
        icon: Icons.animation_rounded,
        tint: Color(0xFFFF6B35),
      ),
      (
        label: '纪录片',
        path: '/documentary',
        icon: Icons.menu_book_rounded,
        tint: Color(0xFF34C759),
      ),
      (
        label: '问 Filmly',
        path: '/ask',
        icon: Icons.auto_awesome_rounded,
        tint: Color(0xFFAF52DE),
      ),
    ];

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        hPad,
        4,
        hPad,
        FilmlyMetrics.bottomScrollClearance(isMobile),
      ),
      children: [
        const Text(
          '快速探索',
          style: TextStyle(
            color: FilmlyPalette.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in shortcuts)
              FilmlyTapScale(
                pressedScale: 0.95,
                onTap: () {
                  HapticFeedback.selectionClick();
                  context.push(item.path);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: FilmlyPalette.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: FilmlyPalette.divider),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(item.icon, size: 16, color: item.tint),
                      const SizedBox(width: 6),
                      Text(
                        item.label,
                        style: const TextStyle(
                          color: FilmlyPalette.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        if (recent.isNotEmpty) ...[
          const SizedBox(height: 22),
          const Text(
            '最近入库',
            style: TextStyle(
              color: FilmlyPalette.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: recent.length.clamp(0, 9),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 12,
              mainAxisSpacing: 14,
              childAspectRatio: 0.54,
            ),
            itemBuilder: (context, index) {
              final media = recent[index];
              final heroTag = FilmlyImageCache.posterHeroTag(
                media.id,
                scope: 'search_recent',
              );
              return MediaPosterCard(
                media: media,
                heroTag: heroTag,
                onTap: () => _openMedia(media, heroTag: heroTag),
              );
            },
          ),
        ] else ...[
          const SizedBox(height: 72),
          const Center(
            child: Text(
              '输入片名开始搜索',
              style: TextStyle(color: FilmlyPalette.textMuted, fontSize: 14),
            ),
          ),
        ],
      ],
    );
  }

  Widget _noResults(String query) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: FilmlyPalette.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: FilmlyPalette.divider),
            ),
            child: const Icon(
              Icons.search_off_rounded,
              size: 28,
              color: FilmlyPalette.textMuted,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '没有找到与「$query」匹配的内容',
            style: const TextStyle(
              color: FilmlyPalette.textSecondary,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultsList(List<Media> results, double hPad, bool isMobile) {
    return ListView.separated(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        hPad,
        4,
        hPad,
        FilmlyMetrics.bottomScrollClearance(isMobile),
      ),
      itemCount: results.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final media = results[index];
        final rating = formatRating(media.rating);
        final heroTag = FilmlyImageCache.posterHeroTag(
          media.id,
          scope: 'search_result',
        );
        return FilmlyTapScale(
          pressedScale: 0.98,
          onTap: () => _openMedia(media, heroTag: heroTag),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: FilmlyPalette.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: FilmlyPalette.divider),
              boxShadow: FilmlyPalette.cardShadow,
            ),
            child: Row(
              children: [
                _MiniPoster(media: media, heroTag: heroTag),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        media.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: FilmlyPalette.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: FilmlyPalette.accentSoft,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              media.type == MediaType.tv ? '电视剧' : '电影',
                              style: const TextStyle(
                                color: FilmlyPalette.accent,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (media.year.isNotEmpty)
                            Text(
                              media.year,
                              style: const TextStyle(
                                color: FilmlyPalette.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          if (rating != null && rating.isNotEmpty)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.star_rounded,
                                  size: 13,
                                  color: FilmlyPalette.ratingGold,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  rating,
                                  style: const TextStyle(
                                    color: FilmlyPalette.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: FilmlyPalette.textMuted,
                  size: 20,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MiniPoster extends StatelessWidget {
  const _MiniPoster({required this.media, this.heroTag});

  final Media media;
  final Object? heroTag;

  @override
  Widget build(BuildContext context) {
    final poster = ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(width: 44, height: 64, child: _image()),
    );
    if (heroTag == null) return poster;
    return Hero(tag: heroTag!, child: poster);
  }

  Widget _image() {
    final path = media.posterPath?.trim() ?? '';
    if (path.isNotEmpty) {
      final url = FilmlyImageCache.posterNetworkUrl(path);
      if (url != null) {
        return FilmlyNetworkImage(
          imageUrl: url,
          fit: BoxFit.cover,
          memCacheWidth: FilmlyImageCache.posterSharedCacheWidth,
          placeholder: (_, _) => _placeholder(),
          errorWidget: (_, _, _) => _placeholder(),
        );
      }
      final file = File(path);
      if (file.existsSync()) {
        return Image.file(
          file,
          fit: BoxFit.cover,
          cacheWidth: FilmlyImageCache.posterSharedCacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _placeholder(),
        );
      }
    }
    return _placeholder();
  }

  Widget _placeholder() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF23283A), Color(0xFF151926)],
        ),
      ),
      alignment: Alignment.center,
      child: Icon(
        media.type == MediaType.tv ? Icons.tv_rounded : Icons.movie_rounded,
        size: 18,
        color: Colors.white.withValues(alpha: 0.45),
      ),
    );
  }
}
