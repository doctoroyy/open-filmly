import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/formatters/rating_formatter.dart';
import '../core/image/filmly_image_cache.dart';
import '../data/models/media.dart';
import '../providers/data_providers.dart';
import 'filmly_design.dart';

/// 影院海报卡片：参考 iOS 网易爆米花海报墙规范，移动端保持纯净无遮挡高清海报，
/// 配合轻触回弹缩放与细腻阴影；桌面端悬停时呈现播放图标与上浮反馈。
class MediaPosterCard extends ConsumerStatefulWidget {
  const MediaPosterCard({
    super.key,
    required this.media,
    this.onTap,
    this.heroTag,
  });

  final Media media;
  final VoidCallback? onTap;

  /// 当同一媒体在当前屏幕唯一时设置 Hero tag，实现向详情页的平滑过渡。
  final Object? heroTag;

  @override
  ConsumerState<MediaPosterCard> createState() => _MediaPosterCardState();
}

class _MediaPosterCardState extends ConsumerState<MediaPosterCard> {
  bool _hovered = false;

  bool get _supportsHover {
    final platform = Theme.of(context).platform;
    return switch (platform) {
      TargetPlatform.android || TargetPlatform.iOS => false,
      _ => true,
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final episodeCountAsync = widget.media.type == MediaType.tv
        ? ref.watch(episodeCountProvider(widget.media.id))
        : null;
    // 仅在桌面端悬停时显示播放蒙层，移动端彻底保持海报纯净通透。
    final showHoverPlay = _supportsHover && _hovered;
    final formattedRating = formatRating(widget.media.rating);

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            transform: Matrix4.translationValues(
              0,
              showHoverPlay ? -4 : 0,
              0,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: t.isDark
                        ? (showHoverPlay ? 0.55 : 0.36)
                        : (showHoverPlay ? 0.22 : 0.14),
                  ),
                  blurRadius: showHoverPlay ? 22 : 13,
                  offset: Offset(0, showHoverPlay ? 10 : 5),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.heroTag != null
                      ? Hero(
                          tag: widget.heroTag!,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: _poster(context),
                          ),
                        )
                      : _poster(context),
                  // 极细内描边：深色模式下以微高光界定黑边海报，浅色模式下防白底融边。
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: t.isDark
                              ? Colors.white.withValues(alpha: 0.10)
                              : Colors.black.withValues(alpha: 0.06),
                          width: 0.6,
                        ),
                      ),
                    ),
                  ),
                  if (_supportsHover)
                    AnimatedOpacity(
                      opacity: showHoverPlay ? 1 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Container(
                        color: Colors.black.withValues(alpha: 0.34),
                        alignment: Alignment.center,
                        child: ClipOval(
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                            child: Container(
                              width: 52,
                              height: 52,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.20),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.28),
                                ),
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 30,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (formattedRating != null && formattedRating.isNotEmpty)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: _ratingBadge(formattedRating),
                    ),
                  if (episodeCountAsync != null)
                    episodeCountAsync.when(
                      data: (count) => count > 0
                          ? Positioned(
                              left: 6,
                              bottom: 6,
                              child: _episodeBadge(count),
                            )
                          : const SizedBox.shrink(),
                      loading: () => const SizedBox.shrink(),
                      error: (_, _) => const SizedBox.shrink(),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          widget.media.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: t.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            height: 1.25,
            letterSpacing: -0.2,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          widget.media.year.isEmpty ? '—' : widget.media.year,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: t.textMuted,
            fontSize: 11,
            fontWeight: FontWeight.w400,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );

    if (!_supportsHover) {
      return FilmlyTapScale(
        key: widget.key,
        onTap: widget.onTap,
        pressedScale: 0.96,
        child: content,
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: widget.key,
        onTap: widget.onTap,
        child: content,
      ),
    );
  }

  Widget _poster(BuildContext context) {
    final posterPath = widget.media.posterPath;
    if (posterPath != null && posterPath.isNotEmpty) {
      final networkUrl = FilmlyImageCache.posterNetworkUrl(posterPath);
      if (networkUrl != null) {
        return FilmlyNetworkImage(
          imageUrl: networkUrl,
          fit: BoxFit.cover,
          memCacheWidth: FilmlyImageCache.posterSharedCacheWidth,
          placeholder: (_, _) => _loadingPlaceholder(context),
          errorWidget: (_, _, _) => _placeholder(context),
        );
      }
      return Image.file(
        File(posterPath),
        fit: BoxFit.cover,
        cacheWidth: FilmlyImageCache.posterSharedCacheWidth,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _placeholder(context),
      );
    }
    return _placeholder(context);
  }

  Widget _loadingPlaceholder(BuildContext context) {
    final t = context.filmly;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [t.surface2, t.surface1],
        ),
      ),
      alignment: Alignment.center,
      child: Icon(
        widget.media.type == MediaType.tv
            ? Icons.tv_rounded
            : Icons.movie_creation_outlined,
        size: 26,
        color: t.textMuted.withValues(alpha: 0.45),
      ),
    );
  }

  Widget _placeholder(BuildContext context) {
    final t = context.filmly;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: t.isDark
              ? const [Color(0xFF1A1D28), Color(0xFF101218)]
              : const [Color(0xFF282521), Color(0xFF181512)],
        ),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            widget.media.type == MediaType.tv
                ? Icons.tv_rounded
                : Icons.movie_creation_outlined,
            size: 32,
            color: Colors.white.withValues(alpha: 0.48),
          ),
          const SizedBox(height: 8),
          Text(
            widget.media.title,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.88),
              fontSize: 12,
              fontWeight: FontWeight.w500,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _ratingBadge(String rating) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.star_rounded,
            size: 11,
            color: Color(0xFFF0A84B),
          ),
          const SizedBox(width: 2),
          Text(
            rating,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              height: 1.1,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _episodeBadge(int count) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '共$count集',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          height: 1.1,
        ),
      ),
    );
  }
}
