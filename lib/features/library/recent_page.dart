import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/image/filmly_image_cache.dart';
import '../../core/platform/open_player.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../data/models/continue_watching_item.dart';
import '../../data/models/media.dart';
import '../../providers/data_providers.dart';
import '../../providers/smb_providers.dart';
import '../../widgets/filmly_design.dart';
import '../../widgets/filmly_error_state.dart';
import '../player/player_page.dart';

/// 最近播放列表页：点击卡片直接续播，点击右侧信息按钮进入影片详情。
class RecentPage extends ConsumerWidget {
  const RecentPage({super.key});

  Future<void> _resume(
    BuildContext context,
    WidgetRef ref,
    ContinueWatchingItem item,
  ) async {
    try {
      await withPlayerLaunchLoading(context, () async {
        final source = await ref
            .read(playbackSourceResolverProvider)
            .resolve(item.media);
        if (!context.mounted) return;
        await openPlayer(
          context,
          PlayerArgs(
            uri: source.uri,
            title: item.media.title,
            mediaId: item.media.id,
            startAt: item.progress.position,
            httpHeaders: source.httpHeaders,
            subtitles: source.subtitles,
          ),
        );
      });
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('播放失败：$error')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final async = ref.watch(continueWatchingProvider);
    final count = async.asData?.value.length;

    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      body: SafeArea(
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
                title: '最近播放',
                subtitle: count == null
                    ? '正在加载观看记录'
                    : (count == 0 ? '暂无观看记录' : '共 $count 部'),
              ),
              SizedBox(height: isMobile ? 16 : 24),
              Expanded(
                child: async.when(
                  loading: () =>
                      const Center(child: FilmlyLoadingIndicator()),
                  error: (e, _) => FilmlyErrorState(
                    message: '加载失败：$e',
                    onRetry: () => ref.invalidate(continueWatchingProvider),
                  ),
                  data: (items) {
                    if (items.isEmpty) {
                      return _emptyState();
                    }
                    return LayoutBuilder(
                      builder: (context, constraints) {
                        final columns = constraints.maxWidth >= 900
                            ? 3
                            : (constraints.maxWidth >= 560 ? 2 : 1);
                        if (columns == 1) {
                          return ListView.separated(
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.only(bottom: 32),
                            itemCount: items.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 16),
                            itemBuilder: (context, index) => _RecentCard(
                              item: items[index],
                              onPlay: () =>
                                  _resume(context, ref, items[index]),
                              onDetail: () => context.push(
                                mediaDetailLocation(items[index].media.id),
                              ),
                            ),
                          );
                        }
                        return GridView.builder(
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.only(bottom: 32),
                          itemCount: items.length,
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: columns,
                                crossAxisSpacing: 16,
                                mainAxisSpacing: 16,
                                childAspectRatio: 1.38,
                              ),
                          itemBuilder: (context, index) => _RecentCard(
                            item: items[index],
                            onPlay: () => _resume(context, ref, items[index]),
                            onDetail: () => context.push(
                              mediaDetailLocation(items[index].media.id),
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

  Widget _emptyState() {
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
              Icons.history_rounded,
              size: 32,
              color: FilmlyPalette.textMuted,
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            '还没有观看记录',
            style: TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 19,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '开始播放任意影片后，这里会自动保存你的续播进度。',
            style: TextStyle(color: FilmlyPalette.textSecondary, fontSize: 13.5),
          ),
        ],
      ),
    );
  }
}

class _RecentCard extends StatelessWidget {
  const _RecentCard({
    required this.item,
    required this.onPlay,
    required this.onDetail,
  });

  final ContinueWatchingItem item;
  final VoidCallback onPlay;
  final VoidCallback onDetail;

  @override
  Widget build(BuildContext context) {
    final media = item.media;
    final fraction = item.progress.fractionWatched.clamp(0.0, 1.0);
    return FilmlyTapScale(
      onTap: onPlay,
      pressedScale: 0.98,
      child: Container(
        decoration: BoxDecoration(
          color: FilmlyPalette.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: FilmlyPalette.divider),
          boxShadow: FilmlyPalette.cardShadow,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _thumb(media),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.56),
                          ],
                          stops: const [0.45, 1.0],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 12,
                    bottom: 14,
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.94),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: FilmlyPalette.primary,
                        size: 22,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 12,
                    bottom: 16,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        item.progress.progressLabel,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      height: 3.5,
                      color: Colors.white.withValues(alpha: 0.25),
                      child: FractionallySizedBox(
                        widthFactor: fraction,
                        alignment: Alignment.centerLeft,
                        child: Container(color: FilmlyPalette.accent),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              child: Row(
                children: [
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
                        if (media.year.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            '${media.type == MediaType.tv ? '电视剧' : '电影'} · ${media.year}',
                            style: const TextStyle(
                              color: FilmlyPalette.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '查看详情',
                    onPressed: onDetail,
                    icon: const Icon(
                      Icons.info_outline_rounded,
                      color: FilmlyPalette.textSecondary,
                      size: 20,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _thumb(Media media) {
    final path = (media.backdropPath?.trim().isNotEmpty == true)
        ? media.backdropPath!.trim()
        : (media.posterPath?.trim() ?? '');
    if (path.isNotEmpty) {
      final url = FilmlyImageCache.networkUrl(path, size: TmdbImageSize.w780);
      if (url != null) {
        return FilmlyNetworkImage(
          imageUrl: url,
          fit: BoxFit.cover,
          memCacheWidth: FilmlyImageCache.backdropThumbCacheWidth,
          placeholder: (_, _) => _placeholder(media),
          errorWidget: (_, _, _) => _placeholder(media),
        );
      }
      final file = File(path);
      if (file.existsSync()) {
        return Image.file(
          file,
          fit: BoxFit.cover,
          cacheWidth: FilmlyImageCache.backdropThumbCacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _placeholder(media),
        );
      }
    }
    return _placeholder(media);
  }

  Widget _placeholder(Media media) {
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
        color: Colors.white.withValues(alpha: 0.4),
        size: 36,
      ),
    );
  }
}
