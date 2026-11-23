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

/// 移动端独立搜索页：自研单色标签探索 + 海报墙推荐，
/// 搜索态展示带 2:3 缩略海报与品牌评分徽标的列表。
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
    final t = context.filmly;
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
            child: Text(
              '搜索',
              style: TextStyle(
                color: t.textPrimary,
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
                ? _noResults(context, trimmed)
                : _resultsList(context, results, hPad, isMobile),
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
    final t = context.filmly;
    const shortcuts = <({String label, String path, IconData icon})>[
      (label: '电影', path: '/movies', icon: Icons.movie_outlined),
      (label: '电视剧', path: '/tv', icon: Icons.tv_outlined),
      (label: '动漫', path: '/anime', icon: Icons.animation_rounded),
      (label: '纪录片', path: '/documentary', icon: Icons.menu_book_outlined),
      (label: '问 Filmly', path: '/ask', icon: Icons.auto_awesome_outlined),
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
        const FilmlySectionHeader(
          title: '快速探索',
          padding: EdgeInsets.only(bottom: 10),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in shortcuts)
              FilmlyChip(
                label: item.label,
                icon: item.icon,
                onTap: () {
                  HapticFeedback.selectionClick();
                  context.push(item.path);
                },
              ),
          ],
        ),
        if (recent.isNotEmpty) ...[
          const SizedBox(height: 22),
          const FilmlySectionHeader(
            title: '最近入库',
            padding: EdgeInsets.only(bottom: 12),
          ),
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
          Center(
            child: Text(
              '输入片名开始搜索',
              style: TextStyle(color: t.textMuted, fontSize: 14),
            ),
          ),
        ],
      ],
    );
  }

  Widget _noResults(BuildContext context, String query) {
    final t = context.filmly;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilmlyCard(
            radius: 20,
            padding: const EdgeInsets.all(18),
            child: Icon(
              Icons.search_off_rounded,
              size: 28,
              color: t.textMuted,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '没有找到与「$query」匹配的内容',
            style: TextStyle(
              color: t.textSecondary,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultsList(
    BuildContext context,
    List<Media> results,
    double hPad,
    bool isMobile,
  ) {
    final t = context.filmly;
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
        return FilmlyCard(
          radius: 14,
          onTap: () => _openMedia(media, heroTag: heroTag),
          padding: const EdgeInsets.all(10),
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
                      style: TextStyle(
                        color: t.textPrimary,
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
                        FilmlyBadge(
                          label: media.type == MediaType.tv ? '电视剧' : '电影',
                          accent: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                        ),
                        if (media.year.isNotEmpty)
                          Text(
                            media.year,
                            style: TextStyle(
                              color: t.textSecondary,
                              fontSize: 12,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        if (rating != null && rating.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.star_rounded,
                                size: 13,
                                color: t.ratingGold,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                rating,
                                style: TextStyle(
                                  color: t.textSecondary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: t.textMuted,
                size: 20,
              ),
            ],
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
          colors: [Color(0xFF1A1D28), Color(0xFF101218)],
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
