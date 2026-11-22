import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;

import '../../core/formatters/rating_formatter.dart';
import '../../core/image/filmly_image_cache.dart';
import '../../core/platform/open_player.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../data/models/episode.dart';
import '../../data/models/media.dart';
import '../../data/models/playback_progress.dart';
import '../../providers/data_providers.dart';
import '../../providers/smb_providers.dart';
import '../../services/library/media_library_entry_factory.dart';
import '../../services/metadata/tmdb_metadata_service.dart';
import '../../data/intelligence/watch_event_repository.dart';
import '../../providers/intelligence_providers.dart';
import '../../widgets/filmly_design.dart';
import '../../widgets/filmly_error_state.dart';
import '../../widgets/media_poster_card.dart';
import '../player/player_page.dart';

/// Path context that works for both absolute filesystem paths and
/// WebDAV/SMB style relative paths (`wd-downloads/...`).
final _pathCtx = p.Context(style: p.Style.posix);

/// 构造分集剧照的多级网络回退候选链（单集剧照 → 剧集横幅 → 剧集海报），自动去重。
List<String> resolveEpisodeStillCandidates({
  required String? stillUrl,
  required Media show,
}) {
  final candidates = <String>[];
  void add(String? url) {
    final trimmed = url?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    if (!candidates.contains(trimmed)) {
      candidates.add(trimmed);
    }
  }

  add(FilmlyImageCache.networkUrl(stillUrl, size: TmdbImageSize.w500));
  final rawBackdrop =
      (show.backdropPath != null && show.backdropPath!.trim().isNotEmpty)
      ? show.backdropPath
      : _extractBackdropPathFromDetails(show.detailsJson);
  add(FilmlyImageCache.networkUrl(rawBackdrop, size: TmdbImageSize.w780));
  add(FilmlyImageCache.posterNetworkUrl(show.posterPath));
  return candidates;
}

String? _extractBackdropPathFromDetails(String? detailsJson) {
  if (detailsJson == null || detailsJson.isEmpty) return null;
  try {
    final decoded = jsonDecode(detailsJson);
    if (decoded is Map<String, dynamic>) {
      final raw = decoded['backdrop_path']?.toString().trim();
      if (raw != null && raw.isNotEmpty && raw != 'null') {
        return raw;
      }
    }
  } catch (_) {
    // 忽略非 JSON details。
  }
  return null;
}

/// 支持多级 URL 回退与本地文件回退的统一网络图片组件，避免单集剧照缺失或失败时出现坏图。
class _FallbackNetworkImage extends StatelessWidget {
  const _FallbackNetworkImage({
    required this.candidates,
    required this.memCacheWidth,
    required this.fallbackBuilder,
    this.localFallbackPath,
    this.alignment = Alignment.center,
  });

  final List<String> candidates;
  final int memCacheWidth;
  final WidgetBuilder fallbackBuilder;
  final String? localFallbackPath;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return _buildAt(context, 0);
  }

  Widget _buildAt(BuildContext context, int index) {
    if (index < candidates.length) {
      return FilmlyNetworkImage(
        key: ValueKey('${index}_${candidates[index]}'),
        imageUrl: candidates[index],
        fit: BoxFit.cover,
        alignment: alignment,
        memCacheWidth: memCacheWidth,
        placeholder: (_, _) => fallbackBuilder(context),
        errorWidget: (_, _, _) => _buildAt(context, index + 1),
      );
    }
    final localPath = localFallbackPath?.trim();
    if (localPath != null &&
        localPath.isNotEmpty &&
        FilmlyImageCache.networkUrl(localPath) == null) {
      final file = File(localPath);
      if (file.existsSync()) {
        return Image.file(
          file,
          fit: BoxFit.cover,
          alignment: alignment,
          cacheWidth: memCacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => fallbackBuilder(context),
        );
      }
    }
    return fallbackBuilder(context);
  }
}

/// Media detail route for a single library item.
class MediaDetailPage extends ConsumerWidget {
  const MediaDetailPage({super.key, required this.id, this.heroTag});

  final String id;

  /// 从列表/货架传入的匹配 Hero tag，使列表海报向详情页封面/海报平滑过渡。
  final Object? heroTag;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(mediaByIdProvider(id));
    final progress = ref
        .watch(playbackProgressByMediaIdProvider(id))
        .asData
        ?.value;

    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      body: async.when(
        loading: () => const SafeArea(
          child: Center(child: FilmlyLoadingIndicator()),
        ),
        error: (e, _) => SafeArea(
          child: FilmlyErrorState(
            message: '加载详情失败：$e',
            onRetry: () => ref.invalidate(mediaByIdProvider(id)),
          ),
        ),
        data: (media) {
          if (media == null) {
            return SafeArea(child: _notFound(context));
          }
          return _content(context, ref, media, progress);
        },
      ),
    );
  }

  Widget _notFound(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 28, 32, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FilmlyInlineHeader(
            leading: FilmlyIconButton(
              icon: Icons.chevron_left_rounded,
              onTap: () => context.canPop() ? context.pop() : context.go('/'),
            ),
            title: '媒体详情',
          ),
          const Expanded(
            child: Center(
              child: Text(
                '未找到该媒体',
                style: TextStyle(color: FilmlyPalette.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _content(
    BuildContext context,
    WidgetRef ref,
    Media media,
    PlaybackProgress? progress,
  ) {
    final resumeProgress = progress?.hasResumePoint == true ? progress : null;

    final backdrop = media.backdropPath?.isNotEmpty == true
        ? media.backdropPath!
        : media.posterPath;

    // Physical path for playback enablement (may point at one season folder).
    final playable = (media.fullPath != null && media.fullPath!.isNotEmpty)
        ? media.fullPath!
        : media.path;
    // Prefer a show-root path (not a single season folder) for TV libraries
    // that were merged from S01/S02/… directories.
    final displayPath = _displaySourcePath(ref, media);

    final isMobile = PlatformCapabilities.isMobile;
    final pagePad = isMobile ? 16.0 : 32.0;

    final scrollBody = CustomScrollView(
      physics: const BouncingScrollPhysics(),
      slivers: [
        // 封面大图 + 底部多段平滑溶入浅灰背景 + 片名/播放/简介。
        SliverToBoxAdapter(
          child: RepaintBoundary(
            child: _CoverWithIntro(
              backdrop: backdrop,
              poster: media.posterPath,
              heroTag: heroTag ?? FilmlyImageCache.posterHeroTag(media.id),
              isMobile: isMobile,
              intro: _DetailIntro(
                media: media,
                resumeProgress: resumeProgress,
                progressDuration: progress?.duration,
                completed: progress?.completed == true,
                progressLabel: progress?.progressLabel,
                isMobile: isMobile,
                onPlay: playable.isEmpty
                    ? null
                    : () => _playMedia(
                        context,
                        ref,
                        media,
                        startAt: resumeProgress?.position,
                      ),
                onRestart: playable.isEmpty
                    ? null
                    : () => _playMedia(context, ref, media),
                onToggleFavorite: () => _toggleFavorite(ref, media),
                onReMatch: () => _showReMatchDialog(context, ref, media),
              ),
            ),
          ),
        ),
        if (media.type == MediaType.tv)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pagePad, 12, pagePad, 28),
            sliver: SliverToBoxAdapter(
              child: RepaintBoundary(
                child: _episodesSection(context, ref, media),
              ),
            ),
          )
        else
          const SliverToBoxAdapter(child: SizedBox(height: 12)),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: pagePad),
          sliver: SliverToBoxAdapter(
            child: RepaintBoundary(child: _CastRow(mediaId: media.id)),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: pagePad),
          sliver: SliverToBoxAdapter(
            child: RepaintBoundary(
              child: _RelatedRecommendationsRow(mediaId: media.id),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            pagePad,
            0,
            pagePad,
            FilmlyMetrics.bottomScrollClearance(isMobile),
          ),
          sliver: SliverToBoxAdapter(
            child: RepaintBoundary(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (displayPath.isNotEmpty)
                    _infoBlock(context, '片源路径', displayPath),
                  if (media.fileHash != null && media.fileHash!.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    _infoBlock(context, '文件哈希', media.fileHash!),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );

    // 移动端采用 iOS 网易爆米花沉浸式全出血顶图 + 滚动联动磨砂顶栏，防止向下滚动时返回键压字。
    if (isMobile) {
      return _MobileImmersiveDetailScaffold(
        title: media.title,
        onBack: () => context.canPop() ? context.pop() : context.go('/'),
        child: scrollBody,
      );
    }

    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DetailTopBar(
            title: media.title,
            onBack: () => context.canPop() ? context.pop() : context.go('/'),
          ),
          Expanded(child: scrollBody),
        ],
      ),
    );
  }

  /// Path shown on the detail page.
  ///
  /// For TV shows, prefer the **show pack folder** recovered from episode
  /// files (e.g. `//wd/电视剧/异星灾变.第1季`), not the library category
  /// (`//wd/电视剧`) and not a per-episode container (`…/S01E10`).
  String _displaySourcePath(WidgetRef ref, Media media) {
    final fallback = (media.fullPath != null && media.fullPath!.isNotEmpty)
        ? media.fullPath!
        : media.path;

    if (media.type != MediaType.tv) {
      return _normalizeDisplayPath(fallback);
    }

    final seasons =
        ref.watch(episodesByShowProvider(media.id)).asData?.value ?? const [];
    final showRoots = <String>{};
    for (final season in seasons) {
      for (final ep in season.episodes) {
        final raw = (ep.fullPath != null && ep.fullPath!.isNotEmpty)
            ? ep.fullPath!
            : ep.path;
        final root = _showPackRootFromEpisodePath(raw);
        if (root.isNotEmpty) showRoots.add(root);
      }
    }

    if (showRoots.isEmpty) {
      final fromFallback = _showPackRootFromEpisodePath(fallback);
      return _normalizeDisplayPath(
        fromFallback.isNotEmpty ? fromFallback : fallback,
      );
    }
    if (showRoots.length == 1) {
      return _normalizeDisplayPath(showRoots.first);
    }
    // Multi-pack show (e.g. 良医1-2季 + 良医第3季): longest common parent.
    return _normalizeDisplayPath(_commonDirPrefix(showRoots.toList()));
  }

  /// Walk up from an episode file/folder past pure season/episode containers
  /// (`S01`, `S01E10`, `第一季`) and stop at the pack folder
  /// (`异星灾变.第1季` keeps its season suffix — that is the show pack).
  static String _showPackRootFromEpisodePath(String raw) {
    var path = raw.trim().replaceAll('\\', '/');
    if (path.isEmpty) return '';

    // Drop filename when it's a video.
    final base = _pathCtx.basename(path);
    if (MediaLibraryEntryFactory.isVideoPath(base) ||
        base.contains('.') &&
            RegExp(
              r'\.(mkv|mp4|avi|mov|m4v|ts|m2ts|wmv|flv|webm)$',
              caseSensitive: false,
            ).hasMatch(base)) {
      path = _pathCtx.dirname(path);
    }

    for (var guard = 0; guard < 6; guard++) {
      final name = _pathCtx.basename(path);
      if (!_isPureSeasonOrEpisodeContainer(name)) break;
      final parent = _pathCtx.dirname(path);
      if (parent.isEmpty || parent == path || parent == '.') break;
      path = parent;
    }
    return path;
  }

  /// Pure containers only — NOT "异星灾变.第1季" / "良医1-2季".
  static bool _isPureSeasonOrEpisodeContainer(String name) {
    final n = name.trim();
    if (n.isEmpty) return false;
    // S01E10
    if (RegExp(r'^s\d{1,2}e\d{1,2}$', caseSensitive: false).hasMatch(n)) {
      return true;
    }
    // S01 / Season 1 / 第一季 / 第1季
    if (RegExp(
      r'^(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百零〇两\d]+季)$',
      caseSensitive: false,
    ).hasMatch(n)) {
      return true;
    }
    // S01.第一季
    if (RegExp(
      r'^s\d{1,2}[\s._\-]+第[一二三四五六七八九十百零〇两\d]+季$',
      caseSensitive: false,
    ).hasMatch(n)) {
      return true;
    }
    return false;
  }

  static String _normalizeDisplayPath(String path) {
    var value = path.trim().replaceAll('\\', '/');
    if (value.isEmpty) return value;
    // Keep a single leading slash style: //share/... or /abs/...
    if (value.startsWith('//')) {
      final rest = value.substring(2).replaceAll(RegExp(r'/+'), '/');
      return '//$rest';
    }
    value = value.replaceAll(RegExp(r'/+'), '/');
    return value;
  }

  static String _commonDirPrefix(List<String> dirs) {
    if (dirs.isEmpty) return '';
    if (dirs.length == 1) return dirs.first;
    // Split carefully: keep leading empty only as a flag, drop bare "/" tokens
    // that path.Context inserts for UNC-style //share paths.
    final split = dirs
        .map((d) {
          final parts = _pathCtx.split(d);
          return parts.where((s) => s.isNotEmpty && s != '/').toList();
        })
        .toList(growable: false);
    final first = split.first;
    var n = first.length;
    for (final parts in split.skip(1)) {
      var i = 0;
      while (i < n && i < parts.length && parts[i] == first[i]) {
        i++;
      }
      n = i;
      if (n == 0) break;
    }
    if (n == 0) return dirs.first;
    final joined = first.take(n).join('/');
    final sample = dirs.first;
    if (sample.startsWith('//')) return '//$joined';
    if (sample.startsWith('/')) return '/$joined';
    return joined;
  }

  Widget _episodesSection(BuildContext context, WidgetRef ref, Media media) {
    final seasonsAsync = ref.watch(episodesByShowProvider(media.id));

    return seasonsAsync.when(
      loading: () => const Center(child: FilmlyLoadingIndicator()),
      error: (e, _) => FilmlyErrorState(
        message: '加载剧集列表失败：$e',
        compact: true,
        onRetry: () => ref.invalidate(episodesByShowProvider(media.id)),
      ),
      data: (seasons) {
        if (seasons.isEmpty) {
          return FilmlyGlassPanel(
            borderRadius: BorderRadius.circular(14),
            padding: const EdgeInsets.all(20),
            child: const Text(
              '暂无剧集数据。扫描包含 S01E01 等命名的文件后，剧集将自动出现在这里。',
              style: TextStyle(
                color: FilmlyPalette.textSecondary,
                fontSize: 14,
                height: 1.5,
              ),
            ),
          );
        }
        return _SeasonEpisodeBrowser(
          seasons: seasons,
          show: media,
          onPlay: (episode) => _playEpisode(context, ref, episode, media),
          onShowDetails: (episode) =>
              _showEpisodeDetails(context, ref, episode, media),
        );
      },
    );
  }

  void _showEpisodeDetails(
    BuildContext context,
    WidgetRef ref,
    Episode episode,
    Media show,
  ) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: FilmlyPalette.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => _EpisodeDetailsSheet(
        episode: episode,
        show: show,
        onPlay: () {
          Navigator.of(sheetContext).pop();
          _playEpisode(context, ref, episode, show);
        },
      ),
    );
  }

  Future<void> _toggleFavorite(WidgetRef ref, Media media) async {
    final next = !media.isFavorite;
    await ref.read(mediaRepositoryProvider).setFavorite(media.id, next);
    if (next) {
      final config = ref.read(configProvider).asData?.value;
      if (config?.aiMemoryEnabled != false) {
        await ref
            .read(personalMemoryServiceProvider)
            .record(
              assetId: media.id,
              kind: WatchEventKind.favorite,
              positionMs: 0,
              payload: {'title': media.title},
            );
      }
    }
    ref.invalidate(mediaByIdProvider(media.id));
    ref.invalidate(favoritesProvider);
  }

  Future<void> _playEpisode(
    BuildContext context,
    WidgetRef ref,
    Episode episode,
    Media show,
  ) async {
    try {
      await withPlayerLaunchLoading(context, () async {
        // Episodes inherit the show's source; resolve to a playable URI so that
        // SMB/WebDAV episodes stream correctly rather than opening a raw id URI.
        final playable = MediaLibraryEntryFactory.episodePlayableMedia(
          episode,
          show,
        );
        final source = await ref
            .read(playbackSourceResolverProvider)
            .resolve(playable);
        final progress = await ref
            .read(playbackProgressRepositoryProvider)
            .getByMediaId(episode.id);
        final startAt = progress != null && progress.hasResumePoint
            ? progress.position
            : null;
        if (!context.mounted) return;
        await openPlayer(
          context,
          PlayerArgs(
            uri: source.uri,
            title: '${show.title} - ${episode.displayLabel}',
            mediaId: episode.id,
            startAt: startAt,
            httpHeaders: source.httpHeaders,
            subtitles: source.subtitles,
            showId: show.id,
            showTitle: show.title,
          ),
        );
      });
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('播放失败：$e')));
    }
  }

  Future<void> _playMedia(
    BuildContext context,
    WidgetRef ref,
    Media media, {
    Duration? startAt,
  }) async {
    try {
      await withPlayerLaunchLoading(context, () async {
        // TV show rows point at a folder / season root — never a playable file.
        // Resolve to: most-recently-watched episode, else first episode.
        if (media.type == MediaType.tv) {
          await _playTvShow(context, ref, media);
          return;
        }
        final source = await ref
            .read(playbackSourceResolverProvider)
            .resolve(media);
        if (!context.mounted) return;
        await openPlayer(
          context,
          PlayerArgs(
            uri: source.uri,
            title: media.title,
            mediaId: media.id,
            startAt: startAt,
            httpHeaders: source.httpHeaders,
            subtitles: source.subtitles,
          ),
        );
      });
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('播放失败：$e')));
    }
  }

  /// Pick the episode to open when the user hits the main Play button on a
  /// TV show detail page.
  ///
  /// - Never played → SxxEyy first episode (sorted)
  /// - Has progress → the episode with the latest [PlaybackProgress.updatedAt],
  ///   resuming if it still has a resume point
  Future<void> _playTvShow(
    BuildContext context,
    WidgetRef ref,
    Media show,
  ) async {
    final episodes = await ref
        .read(episodeRepositoryProvider)
        .getByShow(show.id);
    if (episodes.isEmpty) {
      throw StateError('该剧暂无剧集，请先扫描片源或手动匹配元数据');
    }

    final progressRepo = ref.read(playbackProgressRepositoryProvider);
    Episode target = episodes.first;
    Duration? resumeAt;
    DateTime? latest;

    for (final ep in episodes) {
      final progress = await progressRepo.getByMediaId(ep.id);
      if (progress == null) continue;
      if (latest == null || progress.updatedAt.isAfter(latest)) {
        latest = progress.updatedAt;
        target = ep;
        resumeAt = progress.hasResumePoint ? progress.position : null;
      }
    }

    final playable = MediaLibraryEntryFactory.episodePlayableMedia(
      target,
      show,
    );
    final source = await ref
        .read(playbackSourceResolverProvider)
        .resolve(playable);
    if (!context.mounted) return;
    await openPlayer(
      context,
      PlayerArgs(
        uri: source.uri,
        title: '${show.title} - ${target.displayLabel}',
        mediaId: target.id,
        startAt: resumeAt,
        httpHeaders: source.httpHeaders,
        subtitles: source.subtitles,
        showId: show.id,
        showTitle: show.title,
      ),
    );
  }

  Widget _infoBlock(BuildContext context, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: FilmlyPalette.textMuted,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        SelectableText(
          value,
          style: const TextStyle(
            color: FilmlyPalette.textSecondary,
            fontSize: 13,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  void _showReMatchDialog(BuildContext context, WidgetRef ref, Media media) {
    if (PlatformCapabilities.isMobile) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) {
          final bottomInset = MediaQuery.viewInsetsOf(sheetContext).bottom;
          return Padding(
            padding: EdgeInsets.only(bottom: bottomInset),
            child: SizedBox(
              height: MediaQuery.sizeOf(sheetContext).height * 0.84,
              child: _ReMatchDialog(media: media, asBottomSheet: true),
            ),
          );
        },
      );
      return;
    }
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (context) => _ReMatchDialog(media: media),
    );
  }
}

/// NetEase-style season tabs with one horizontal row for the selected season.
class _SeasonEpisodeBrowser extends StatefulWidget {
  const _SeasonEpisodeBrowser({
    required this.seasons,
    required this.show,
    required this.onPlay,
    required this.onShowDetails,
  });

  final List<Season> seasons;
  final Media show;
  final ValueChanged<Episode> onPlay;
  final ValueChanged<Episode> onShowDetails;

  @override
  State<_SeasonEpisodeBrowser> createState() => _SeasonEpisodeBrowserState();
}

class _SeasonEpisodeBrowserState extends State<_SeasonEpisodeBrowser> {
  late int _selectedSeason;

  @override
  void initState() {
    super.initState();
    _selectedSeason = widget.seasons.first.number;
  }

  @override
  void didUpdateWidget(covariant _SeasonEpisodeBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.seasons.any((season) => season.number == _selectedSeason)) {
      _selectedSeason = widget.seasons.first.number;
    }
  }

  @override
  Widget build(BuildContext context) {
    final season = widget.seasons.firstWhere(
      (item) => item.number == _selectedSeason,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 46,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: widget.seasons.length,
            separatorBuilder: (_, _) => const SizedBox(width: 32),
            itemBuilder: (context, index) {
              final item = widget.seasons[index];
              final selected = item.number == _selectedSeason;
              return GestureDetector(
                key: Key('season_tab_${item.number}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _selectedSeason = item.number),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.only(top: 4, bottom: 9),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: selected
                            ? FilmlyPalette.textPrimary
                            : Colors.transparent,
                        width: 3,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        '第${item.number}季',
                        style: TextStyle(
                          color: selected
                              ? FilmlyPalette.textPrimary
                              : FilmlyPalette.textMuted,
                          fontSize: 17,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${item.episodes.length}集',
                        style: TextStyle(
                          color: selected
                              ? FilmlyPalette.textSecondary
                              : FilmlyPalette.textMuted.withValues(alpha: 0.78),
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 14),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: SizedBox(
            key: ValueKey(_selectedSeason),
            height: 176,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: season.episodes.length,
              separatorBuilder: (_, _) => const SizedBox(width: 16),
              itemBuilder: (context, index) {
                final episode = season.episodes[index];
                return _EpisodeCard(
                  key: Key('episode_card_${episode.id}'),
                  episode: episode,
                  show: widget.show,
                  onPlay: () => widget.onPlay(episode),
                  onShowDetails: () => widget.onShowDetails(episode),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _EpisodeCard extends ConsumerStatefulWidget {
  const _EpisodeCard({
    super.key,
    required this.episode,
    required this.show,
    required this.onPlay,
    required this.onShowDetails,
  });

  final Episode episode;
  final Media show;
  final VoidCallback onPlay;
  final VoidCallback onShowDetails;

  @override
  ConsumerState<_EpisodeCard> createState() => _EpisodeCardState();
}

class _EpisodeCardState extends ConsumerState<_EpisodeCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final episodeMeta = ref.watch(
      episodeDetailsProvider((
        showId: widget.show.id,
        season: widget.episode.seasonNumber,
        episode: widget.episode.episodeNumber,
      )).select(
        (a) => (
          isLoading: a.isLoading && !a.hasValue,
          details: a.asData?.value,
        ),
      ),
    );
    final details = episodeMeta.details;
    final title = details?.name.isNotEmpty == true
        ? details!.name
        : (widget.episode.title.isEmpty
              ? '第 ${widget.episode.episodeNumber} 集'
              : widget.episode.title);

    final watchedFraction = ref.watch(
      playbackProgressByMediaIdProvider(widget.episode.id).select(
        (a) => a.asData?.value?.fractionWatched.clamp(0.0, 1.0) ?? 0.0,
      ),
    );
    final hasProgress = watchedFraction > 0.0;

    final isMobile = PlatformCapabilities.isMobile;
    final showInfoButton = isMobile || _hovered;

    return SizedBox(
      width: isMobile ? 204 : 224,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: FilmlyTapScale(
          onTap: widget.onPlay,
          pressedScale: 0.97,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(11),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.10),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        episodeMeta.isLoading
                            ? _stillPlaceholder()
                            : _still(details?.stillUrl),
                        if (!isMobile)
                          AnimatedOpacity(
                            opacity: _hovered ? 1 : 0,
                            duration: const Duration(milliseconds: 150),
                            child: ColoredBox(
                              color: Colors.black.withValues(alpha: 0.24),
                              child: const Center(
                                child: Icon(
                                  Icons.play_circle_fill_rounded,
                                  color: Colors.white,
                                  size: 38,
                                ),
                              ),
                            ),
                          ),
                        Positioned(
                          left: 7,
                          bottom: hasProgress ? 9 : 7,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.58),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              'E${widget.episode.episodeNumber.toString().padLeft(2, '0')}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        if (hasProgress)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: SizedBox(
                              height: 3,
                              child: Stack(
                                children: [
                                  ColoredBox(
                                    color: Colors.white.withValues(alpha: 0.32),
                                    child: const SizedBox.expand(),
                                  ),
                                  FractionallySizedBox(
                                    widthFactor: watchedFraction,
                                    child: const ColoredBox(
                                      color: FilmlyPalette.accent,
                                      child: SizedBox.expand(),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (showInfoButton)
                          Positioned(
                            top: 7,
                            right: 7,
                            child: GestureDetector(
                              onTap: widget.onShowDetails,
                              child: Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.54),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.info_outline_rounded,
                                  color: Colors.white,
                                  size: 16,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '${widget.episode.episodeNumber}. $title',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _still(String? url) {
    final candidates = resolveEpisodeStillCandidates(
      stillUrl: url,
      show: widget.show,
    );
    return _FallbackNetworkImage(
      candidates: candidates,
      localFallbackPath: widget.show.posterPath,
      memCacheWidth: FilmlyImageCache.backdropThumbCacheWidth,
      fallbackBuilder: (_) => _stillPlaceholder(),
    );
  }

  Widget _stillPlaceholder() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFDDE2E7), Color(0xFFEEF1F3)],
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        'E${widget.episode.episodeNumber.toString().padLeft(2, '0')}',
        style: const TextStyle(
          color: FilmlyPalette.textMuted,
          fontSize: 24,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.5,
        ),
      ),
    );
  }
}

/// Bottom sheet showing a single episode's TMDB metadata (still, overview,
/// air date), fetched on demand. Falls back gracefully when unavailable.
class _EpisodeDetailsSheet extends ConsumerWidget {
  const _EpisodeDetailsSheet({
    required this.episode,
    required this.show,
    required this.onPlay,
  });

  final Episode episode;
  final Media show;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detailsAsync = ref.watch(
      episodeDetailsProvider((
        showId: show.id,
        season: episode.seasonNumber,
        episode: episode.episodeNumber,
      )),
    );

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: FilmlyPalette.surfaceStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'S${episode.seasonNumber.toString().padLeft(2, '0')}'
                        'E${episode.episodeNumber.toString().padLeft(2, '0')}',
                        style: const TextStyle(
                          color: FilmlyPalette.textMuted,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      detailsAsync.when(
                        loading: () => _body(
                          title: episode.title.isEmpty
                              ? episode.displayLabel
                              : episode.title,
                          child: const Padding(
                            padding: EdgeInsets.symmetric(vertical: 24),
                            child: Center(
                              child: FilmlyLoadingIndicator(radius: 10),
                            ),
                          ),
                        ),
                        error: (_, _) => _body(
                          title: episode.title.isEmpty
                              ? episode.displayLabel
                              : episode.title,
                          child: const _Hint('暂时无法获取本集详情'),
                        ),
                        data: (details) {
                          final title = (details?.name.isNotEmpty ?? false)
                              ? details!.name
                              : (episode.title.isEmpty
                                    ? episode.displayLabel
                                    : episode.title);
                          return _body(
                            title: title,
                            still: details?.stillUrl,
                            airDate: details?.airDate,
                            rating: details?.rating,
                            overview: details?.overview,
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              FilmlyTapScale(
                onTap: onPlay,
                pressedScale: 0.97,
                child: Container(
                  height: 48,
                  decoration: BoxDecoration(
                    color: FilmlyPalette.primary,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                      SizedBox(width: 6),
                      Text(
                        '播放本集',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body({
    required String title,
    String? still,
    String? airDate,
    String? rating,
    String? overview,
    Widget? child,
  }) {
    final stillCandidates = resolveEpisodeStillCandidates(
      stillUrl: still,
      show: show,
    );
    final hasLocalFallback =
        show.posterPath != null &&
        show.posterPath!.trim().isNotEmpty &&
        FilmlyImageCache.networkUrl(show.posterPath) == null &&
        File(show.posterPath!.trim()).existsSync();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: FilmlyPalette.textPrimary,
            fontSize: 19,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
        if (stillCandidates.isNotEmpty || hasLocalFallback) ...[
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: _FallbackNetworkImage(
                candidates: stillCandidates,
                localFallbackPath: show.posterPath,
                memCacheWidth: FilmlyImageCache.backdropThumbCacheWidth,
                fallbackBuilder: (_) => Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFFDDE2E7), Color(0xFFEEF1F3)],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        if ((airDate != null && airDate.isNotEmpty) ||
            (rating != null && rating.isNotEmpty)) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              if (airDate != null && airDate.isNotEmpty) ...[
                const Icon(
                  Icons.calendar_today_rounded,
                  size: 13,
                  color: FilmlyPalette.textMuted,
                ),
                const SizedBox(width: 5),
                Text(
                  airDate,
                  style: const TextStyle(
                    color: FilmlyPalette.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(width: 16),
              ],
              if (rating != null && rating.isNotEmpty) ...[
                const Icon(
                  Icons.star_rounded,
                  size: 15,
                  color: Color(0xFFFFC857),
                ),
                const SizedBox(width: 4),
                Text(
                  formatRating(rating) ?? rating,
                  style: const TextStyle(
                    color: FilmlyPalette.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
        ],
        if (overview != null && overview.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            overview,
            style: const TextStyle(
              color: FilmlyPalette.textSecondary,
              fontSize: 14,
              height: 1.55,
            ),
          ),
        ],
        ?child,
      ],
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Text(
        message,
        style: const TextStyle(color: FilmlyPalette.textMuted, fontSize: 14),
      ),
    );
  }
}

/// 移动端沉浸式详情页容器：顶部全出血封面时保持透明悬浮返回键，
/// 向下滚动后平滑过渡为浅色毛玻璃导航栏与居中片名，避免返回键压住内容文字。
class _MobileImmersiveDetailScaffold extends StatefulWidget {
  const _MobileImmersiveDetailScaffold({
    required this.title,
    required this.onBack,
    required this.child,
  });

  final String title;
  final VoidCallback onBack;
  final Widget child;

  @override
  State<_MobileImmersiveDetailScaffold> createState() =>
      _MobileImmersiveDetailScaffoldState();
}

class _MobileImmersiveDetailScaffoldState
    extends State<_MobileImmersiveDetailScaffold> {
  final ValueNotifier<double> _collapseNotifier = ValueNotifier<double>(0.0);

  @override
  void dispose() {
    _collapseNotifier.dispose();
    super.dispose();
  }

  bool _handleScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final next = ((notification.metrics.pixels - 96.0) / 84.0).clamp(0.0, 1.0);
    final current = _collapseNotifier.value;
    if ((next - current).abs() >= 0.02 ||
        (next == 0.0 && current != 0.0) ||
        (next == 1.0 && current != 1.0)) {
      _collapseNotifier.value = next;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _handleScroll,
      child: Stack(
        children: [
          RepaintBoundary(child: widget.child),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: ValueListenableBuilder<double>(
              valueListenable: _collapseNotifier,
              builder: (context, t, _) {
                final darkStatus = t > 0.5;
                final buttonBg = Color.lerp(
                  Colors.black.withValues(alpha: 0.42),
                  FilmlyPalette.card.withValues(alpha: 0.92),
                  t,
                )!;
                final buttonBorder = Color.lerp(
                  Colors.white.withValues(alpha: 0.18),
                  FilmlyPalette.divider,
                  t,
                )!;
                final iconColor = Color.lerp(
                  Colors.white,
                  FilmlyPalette.textPrimary,
                  t,
                )!;

                final barContent = DecoratedBox(
                  decoration: BoxDecoration(
                    color: FilmlyPalette.background.withValues(
                      alpha: 0.90 * t,
                    ),
                    border: Border(
                      bottom: BorderSide(
                        color: FilmlyPalette.divider.withValues(alpha: t),
                        width: 0.6,
                      ),
                    ),
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                      child: Row(
                        children: [
                          FilmlyTapScale(
                            onTap: widget.onBack,
                            pressedScale: 0.92,
                            child: Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: buttonBg,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: buttonBorder,
                                  width: 0.8,
                                ),
                              ),
                              child: Icon(
                                Icons.chevron_left_rounded,
                                color: iconColor,
                                size: 26,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: t <= 0.01
                                ? const SizedBox.shrink()
                                : Text(
                                    widget.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: FilmlyPalette.textPrimary
                                          .withValues(alpha: t),
                                      fontSize: 16.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.25,
                                    ),
                                  ),
                          ),
                          const SizedBox(width: 48),
                        ],
                      ),
                    ),
                  ),
                );

                return AnnotatedRegion<SystemUiOverlayStyle>(
                  value: darkStatus
                      ? SystemUiOverlayStyle.dark
                      : SystemUiOverlayStyle.light,
                  child: RepaintBoundary(
                    child: t <= 0.01
                        ? barContent
                        : ClipRect(
                            child: BackdropFilter(
                              filter: ImageFilter.blur(
                                sigmaX: 18,
                                sigmaY: 18,
                              ),
                              child: barContent,
                            ),
                          ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Top navigation: back + compact title only.
/// Favorite / re-match sit next to the large title in [_DetailIntro].
class _DetailTopBar extends StatelessWidget {
  const _DetailTopBar({required this.title, required this.onBack});

  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    // Material IconButton only — cupertino_native glass buttons paint outside
    // their layout bounds on iOS and overlap the title text.
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            icon: const Icon(
              Icons.chevron_left_rounded,
              color: FilmlyPalette.textPrimary,
              size: 28,
            ),
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(8),
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          ),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: FilmlyPalette.textPrimary,
                fontSize: 17,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionIconButton extends StatelessWidget {
  const _ActionIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tint,
    this.elevated = false,
  });

  final IconData icon;
  final VoidCallback onTap;
  final Color? tint;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    if (elevated) {
      return FilmlyTapScale(
        onTap: onTap,
        pressedScale: 0.93,
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: FilmlyPalette.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: FilmlyPalette.divider),
            boxShadow: FilmlyPalette.cardShadow,
          ),
          child: Icon(icon, color: tint ?? FilmlyPalette.textPrimary, size: 21),
        ),
      );
    }
    return IconButton(
      onPressed: onTap,
      icon: Icon(icon, color: tint ?? FilmlyPalette.textPrimary, size: 22),
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(8),
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
    );
  }
}

/// 封面大图 + 简介连续区块：封面顶部带柔和压暗，底部多段梯度溶入画布背景色。
class _CoverWithIntro extends StatelessWidget {
  const _CoverWithIntro({
    required this.backdrop,
    required this.poster,
    required this.intro,
    this.heroTag,
    this.isMobile = false,
  });

  final String? backdrop;
  final String? poster;
  final Widget intro;
  final Object? heroTag;
  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final topInset = isMobile ? MediaQuery.paddingOf(context).top : 0.0;
    final coverHeight = isMobile
        ? (width / 1.38 + topInset).clamp(248.0, 340.0)
        : (width / 1.9).clamp(260.0, 460.0);
    final overlap = isMobile
        ? (coverHeight * 0.20).clamp(44.0, 68.0)
        : (coverHeight * 0.28).clamp(72.0, 130.0);
    final hPad = isMobile ? 16.0 : 36.0;
    final coverChild = _coverImage();

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // 预热与列表一致的 w500 海报及共享解码档位，确保返回列表页时内存缓存始终处于 live 状态。
        if (poster != null && poster!.isNotEmpty)
          Positioned(
            left: 0,
            top: 0,
            width: 1,
            height: 1,
            child: Opacity(
              opacity: 0.0,
              child: IgnorePointer(child: _posterWarmupImage(poster!)),
            ),
          ),
        SizedBox(
          height: coverHeight,
          width: double.infinity,
          child: heroTag != null
              ? Hero(tag: heroTag!, child: coverChild)
              : coverChild,
        ),
        if (isMobile)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topInset + 64,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.42),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
        // 多段平滑溶入画布底色（#F5F6F8），避免封面与内容区出现生硬割裂线。
        Positioned(
          left: 0,
          right: 0,
          top: coverHeight * (isMobile ? 0.34 : 0.42),
          bottom: 0,
          child: const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x00F5F6F8),
                    Color(0x38F5F6F8),
                    Color(0x99F5F6F8),
                    Color(0xEEF5F6F8),
                    FilmlyPalette.background,
                    FilmlyPalette.background,
                  ],
                  stops: [0.0, 0.20, 0.42, 0.64, 0.82, 1.0],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, coverHeight - overlap, hPad, 4),
          child: intro,
        ),
      ],
    );
  }

  Widget _posterWarmupImage(String posterPath) {
    final url = FilmlyImageCache.posterNetworkUrl(posterPath);
    if (url != null) {
      return FilmlyNetworkImage(
        imageUrl: url,
        fit: BoxFit.cover,
        memCacheWidth: FilmlyImageCache.posterSharedCacheWidth,
      );
    }
    final asFile = File(posterPath);
    if (asFile.existsSync()) {
      return Image.file(
        asFile,
        fit: BoxFit.cover,
        cacheWidth: FilmlyImageCache.posterSharedCacheWidth,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _coverImage() {
    final hasDistinctBackdrop = backdrop != null &&
        backdrop!.isNotEmpty &&
        backdrop != poster;
    final path = (backdrop != null && backdrop!.isNotEmpty)
        ? backdrop!
        : poster;
    if (path == null || path.isEmpty) return _placeholder();

    final targetCacheWidth = hasDistinctBackdrop
        ? FilmlyImageCache.heroCoverCacheWidth
        : FilmlyImageCache.posterSharedCacheWidth;

    if (!path.startsWith('http://') && !path.startsWith('https://')) {
      final asFile = File(path);
      final looksLikeLocal =
          path.length > 4 && !path.startsWith('/') || asFile.existsSync();
      if (looksLikeLocal && asFile.existsSync()) {
        return Image.file(
          asFile,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          alignment: Alignment.topCenter,
          cacheWidth: targetCacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _placeholder(),
        );
      }
    }

    // 若没有独立 backdrop 而回退到 poster，则直接复用列表页已缓存的 w500 URL 与解码档位，实现零等待秒开。
    final primaryUrl = hasDistinctBackdrop
        ? FilmlyImageCache.networkUrl(path, size: TmdbImageSize.w1280)
        : FilmlyImageCache.posterNetworkUrl(path);
    final fallbackPosterUrl = hasDistinctBackdrop
        ? FilmlyImageCache.posterNetworkUrl(poster)
        : null;
    final candidates = <String>[
      ?primaryUrl,
      if (fallbackPosterUrl != null && fallbackPosterUrl != primaryUrl)
        fallbackPosterUrl,
    ];
    if (candidates.isEmpty) return _placeholder();

    return _FallbackNetworkImage(
      candidates: candidates,
      localFallbackPath: poster,
      alignment: Alignment.topCenter,
      memCacheWidth: targetCacheWidth,
      fallbackBuilder: (_) => _placeholder(),
    );
  }

  Widget _placeholder() {
    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1F2538), Color(0xFF333D58)],
        ),
      ),
    );
  }
}

/// Baomihua intro: title (+ rematch/favorite) → [play | meta + 2-line overview].
class _DetailIntro extends StatelessWidget {
  const _DetailIntro({
    required this.media,
    required this.resumeProgress,
    this.progressDuration,
    required this.completed,
    required this.progressLabel,
    required this.onPlay,
    required this.onRestart,
    required this.onToggleFavorite,
    required this.onReMatch,
    this.isMobile = false,
  });

  final Media media;
  final PlaybackProgress? resumeProgress;
  final Duration? progressDuration;
  final bool completed;
  final String? progressLabel;
  final VoidCallback? onPlay;
  final VoidCallback? onRestart;
  final VoidCallback onToggleFavorite;
  final VoidCallback onReMatch;
  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final formattedRating = formatRating(media.rating);
    final dateText =
        (media.releaseDate != null && media.releaseDate!.isNotEmpty)
        ? media.releaseDate!
        : media.year;
    final durationMinutes = progressDuration != null &&
            progressDuration!.inMinutes > 0
        ? progressDuration!.inMinutes
        : null;
    final durationText = durationMinutes != null ? '$durationMinutes 分钟' : '';
    final localizedGenres = media.genres
        .map(_localizeGenreName)
        .where((g) => g.isNotEmpty)
        .toList(growable: false);
    final meta = <String>[
      if (formattedRating != null && formattedRating.isNotEmpty)
        '★ $formattedRating',
      if (dateText.isNotEmpty) dateText,
      if (durationText.isNotEmpty) durationText,
      ...localizedGenres.take(3),
    ].join('  ');

    final playLabel = resumeProgress != null ? '继续播放' : '播放';
    final showRestart = resumeProgress != null || completed;
    final overview = media.overview?.trim() ?? '';
    final titleStyle = TextStyle(
      color: FilmlyPalette.textPrimary,
      fontSize: isMobile ? 26 : 26,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.6,
      height: 1.15,
    );

    if (isMobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            media.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: titleStyle,
          ),
          if (formattedRating != null ||
              dateText.isNotEmpty ||
              durationText.isNotEmpty ||
              localizedGenres.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (formattedRating != null && formattedRating.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: FilmlyPalette.ratingGold.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.star_rounded,
                          size: 13,
                          color: FilmlyPalette.ratingGold,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          formattedRating,
                          style: const TextStyle(
                            color: Color(0xFFB4690E),
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (dateText.isNotEmpty) _metaChip(dateText),
                if (durationText.isNotEmpty) _metaChip(durationText),
                for (final genre in localizedGenres.take(3)) _metaChip(genre),
              ],
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _playButton(
                  label: playLabel,
                  filled: true,
                  onTap: onPlay,
                  large: true,
                ),
              ),
              const SizedBox(width: 10),
              _ActionIconButton(
                icon: media.isFavorite
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                onTap: onToggleFavorite,
                tint: media.isFavorite ? const Color(0xFFFF3B30) : null,
                elevated: true,
              ),
              const SizedBox(width: 8),
              _ActionIconButton(
                key: const Key('detail_re-match_button'),
                icon: Icons.auto_fix_high_rounded,
                onTap: onReMatch,
                elevated: true,
              ),
            ],
          ),
          if (showRestart) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                _playButton(
                  label: completed ? '重新播放' : '从头播放',
                  filled: false,
                  onTap: onRestart,
                ),
                if (resumeProgress != null && progressLabel != null) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '上次播放到 $progressLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (overview.isNotEmpty) ...[
            const SizedBox(height: 16),
            _ClampedOverview(text: overview, title: media.title),
          ] else if (media.tmdbId != null) ...[
            const SizedBox(height: 14),
            const Text(
              '暂无剧情简介',
              style: TextStyle(
                color: FilmlyPalette.textMuted,
                fontSize: 13,
                height: 1.5,
              ),
            ),
          ],
        ],
      );
    }

    final actionButtons = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ActionIconButton(
          key: const Key('detail_re-match_button'),
          icon: Icons.auto_fix_high_rounded,
          onTap: onReMatch,
        ),
        _ActionIconButton(
          icon: media.isFavorite
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          onTap: onToggleFavorite,
          tint: media.isFavorite ? const Color(0xFFFF3B30) : null,
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Text(
                media.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: titleStyle,
              ),
            ),
            const SizedBox(width: 8),
            actionButtons,
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 560;
            final playColumn = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _playButton(label: playLabel, filled: true, onTap: onPlay),
                if (showRestart) ...[
                  const SizedBox(height: 10),
                  _playButton(
                    label: completed ? '重新播放' : '从头播放',
                    filled: false,
                    onTap: onRestart,
                  ),
                ],
              ],
            );
            final infoColumn = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (meta.isNotEmpty)
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: FilmlyPalette.textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      height: 1.3,
                    ),
                  ),
                if (overview.isNotEmpty) ...[
                  if (meta.isNotEmpty) const SizedBox(height: 6),
                  _ClampedOverview(text: overview, title: media.title),
                ],
              ],
            );

            if (!wide) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  playColumn,
                  if (resumeProgress != null && progressLabel != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      '上次播放到 $progressLabel',
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (meta.isNotEmpty || overview.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    infoColumn,
                  ],
                ],
              );
            }

            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                playColumn,
                const SizedBox(width: 20),
                Expanded(child: infoColumn),
              ],
            );
          },
        ),
      ],
    );
  }

  /// 将 TMDB 返回的英文/混合类型标签统一映射为简体中文。
  static String _localizeGenreName(String raw) {
    final trimmed = raw.trim();
    return switch (trimmed.toLowerCase()) {
      'sci-fi & fantasy' || 'science fiction & fantasy' => '科幻奇幻',
      'action & adventure' => '动作冒险',
      'war & politics' => '战争政治',
      'science fiction' || 'sci-fi' => '科幻',
      'action' => '动作',
      'adventure' => '冒险',
      'animation' => '动画',
      'comedy' => '喜剧',
      'crime' => '犯罪',
      'documentary' => '纪录',
      'drama' => '剧情',
      'family' => '家庭',
      'fantasy' => '奇幻',
      'history' => '历史',
      'horror' => '恐怖',
      'kids' => '儿童',
      'music' => '音乐',
      'mystery' => '悬疑',
      'news' => '新闻',
      'reality' => '真人秀',
      'romance' => '爱情',
      'soap' => '肥皂剧',
      'talk' => '脱口秀',
      'thriller' => '惊悚',
      'tv movie' => '电视电影',
      'war' => '战争',
      'western' => '西部',
      _ => trimmed,
    };
  }

  Widget _metaChip(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: FilmlyPalette.surface,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: FilmlyPalette.textSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _playButton({
    required String label,
    required bool filled,
    required VoidCallback? onTap,
    bool large = false,
  }) {
    final enabled = onTap != null;
    final button = Container(
      height: large ? 48 : 40,
      padding: EdgeInsets.symmetric(horizontal: large ? 20 : 18),
      decoration: BoxDecoration(
        color: filled
            ? FilmlyPalette.primary.withValues(alpha: enabled ? 1 : 0.45)
            : FilmlyPalette.card,
        borderRadius: BorderRadius.circular(large ? 14 : 10),
        border: filled ? null : Border.all(color: FilmlyPalette.divider),
        boxShadow: filled
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: enabled ? 0.16 : 0.05),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: large ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            filled ? Icons.play_arrow_rounded : Icons.restart_alt_rounded,
            size: large ? 22 : 20,
            color: filled ? Colors.white : FilmlyPalette.textPrimary,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: filled ? Colors.white : FilmlyPalette.textPrimary,
              fontSize: large ? 15 : 13.5,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
          ),
        ],
      ),
    );
    return FilmlyTapScale(
      onTap: onTap,
      pressedScale: 0.97,
      child: button,
    );
  }
}

/// Exactly 2 lines of overview; when truncated, a blue「更多」sits at the end
/// of the second line (Baomihua) and opens the full synopsis dialog.
class _ClampedOverview extends StatelessWidget {
  const _ClampedOverview({required this.text, required this.title});

  final String text;
  final String title;

  static const _style = TextStyle(
    color: FilmlyPalette.textSecondary,
    fontSize: 13,
    height: 1.55,
  );

  static const _moreStyle = TextStyle(
    color: FilmlyPalette.accent,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    height: 1.55,
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final full = TextPainter(
          text: const TextSpan(text: '占', style: _style),
          textDirection: TextDirection.ltr,
        )..layout();
        final lineH = full.height;
        final twoLineH = lineH * 2;

        final measure = TextPainter(
          text: TextSpan(text: text, style: _style),
          maxLines: 2,
          textDirection: TextDirection.ltr,
          ellipsis: '…',
        )..layout(maxWidth: maxW);
        final overflows = measure.didExceedMaxLines;

        if (!overflows) {
          return Text(text, maxLines: 2, style: _style);
        }

        // Reserve room for「更多」on the second line; fade the body into it.
        final morePainter = TextPainter(
          text: const TextSpan(text: '更多', style: _moreStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        final moreW = morePainter.width + 2;

        return SizedBox(
          height: twoLineH,
          width: maxW,
          child: Stack(
            children: [
              // Body text with trailing padding so ellipsis doesn't sit under 更多.
              Padding(
                padding: EdgeInsets.only(right: moreW),
                child: Text(
                  text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: _style,
                ),
              ),
              // Soft white wash into the 更多 chip.
              Positioned(
                right: moreW - 8,
                bottom: 0,
                width: 28,
                height: lineH,
                child: const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Color(0x00F5F6F8), FilmlyPalette.background],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 0,
                bottom: 0,
                height: lineH,
                child: GestureDetector(
                  onTap: () => _showFullOverview(context),
                  behavior: HitTestBehavior.opaque,
                  child: const Align(
                    alignment: Alignment.centerRight,
                    child: Text('更多', style: _moreStyle),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showFullOverview(BuildContext context) {
    if (PlatformCapabilities.isMobile) {
      showModalBottomSheet<void>(
        context: context,
        backgroundColor: FilmlyPalette.card,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        builder: (ctx) => SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: FilmlyPalette.surfaceStrong,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    title,
                    style: const TextStyle(
                      color: FilmlyPalette.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: Text(
                        text,
                        style: const TextStyle(
                          color: FilmlyPalette.textSecondary,
                          fontSize: 14.5,
                          height: 1.68,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return;
    }
    showDialog<void>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Text(
            title,
            style: const TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: SizedBox(
            width: 480,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.5,
              ),
              child: SingleChildScrollView(
                child: Text(
                  text,
                  style: const TextStyle(
                    color: FilmlyPalette.textSecondary,
                    fontSize: 14,
                    height: 1.65,
                  ),
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text(
                '关闭',
                style: TextStyle(color: FilmlyPalette.accent),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 详情页「相关演员」横向圆形头像+姓名+角色栏（网易爆米花风格）。
///
/// - 缓存命中或请求成功时直接渲染演员横向滚动列表；
/// - 头像统一使用 [FilmlyNetworkImage] 并解析为 [TmdbImageSize.w185] 分辨率；
/// - 网络失败且无本地缓存时显示轻量占位「演员信息加载失败 · 重试」；
/// - 未匹配 TMDB、未配置 TMDB Key 或该条目确实无演员数据时隐藏。
class _CastRow extends ConsumerWidget {
  const _CastRow({required this.mediaId});

  final String mediaId;

  static const int _avatarMemCacheWidth = 240;

  String? _resolveProfileUrl(String? rawUrl) {
    final value = rawUrl?.trim();
    if (value == null || value.isEmpty) return null;
    if (value.contains('/t/p/w500/')) {
      return value.replaceFirst('/t/p/w500/', '/t/p/w185/');
    }
    return FilmlyImageCache.networkUrl(value, size: TmdbImageSize.w185) ??
        value;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final castAsync = ref.watch(castProvider(mediaId));
    final media = ref.watch(mediaByIdProvider(mediaId)).asData?.value;
    final config = ref.watch(configProvider).asData?.value;

    if (castAsync.hasError && !castAsync.hasValue) {
      final error = castAsync.error;
      final kind = error is TmdbCreditsFetchException
          ? error.kind
          : TmdbCreditsErrorKind.httpError;
      final isConfigIssue =
          kind == TmdbCreditsErrorKind.invalidApiKey ||
          kind == TmdbCreditsErrorKind.missingApiKey;
      final message = switch (kind) {
        TmdbCreditsErrorKind.timeout => '连接 TMDB 超时 · 重试',
        TmdbCreditsErrorKind.network => '网络请求失败 · 重试',
        TmdbCreditsErrorKind.invalidApiKey => 'TMDB Key 无效 · 去设置',
        TmdbCreditsErrorKind.missingApiKey => '配置 TMDB Key 查看演员 · 去设置',
        TmdbCreditsErrorKind.httpError => '演员信息加载失败 · 重试',
      };
      return _statusBanner(
        buttonKey: isConfigIssue
            ? const Key('detail_cast_config_button')
            : const Key('detail_cast_retry_button'),
        icon: isConfigIssue ? Icons.settings_rounded : Icons.refresh_rounded,
        label: message,
        onTap: isConfigIssue
            ? () => context.push('/config')
            : () => ref.invalidate(castProvider(mediaId)),
      );
    }

    final cast = castAsync.asData?.value ?? const [];
    if (cast.isEmpty) {
      final needsApiKey =
          !castAsync.isLoading &&
          media?.tmdbId != null &&
          config != null &&
          config.tmdbApiKey.trim().isEmpty;
      if (needsApiKey) {
        return _statusBanner(
          buttonKey: const Key('detail_cast_config_button'),
          icon: Icons.vpn_key_rounded,
          label: '配置 TMDB Key 查看演员 · 去设置',
          onTap: () => context.push('/config'),
        );
      }
      return const SizedBox.shrink();
    }

    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 2.0);
    final castRowHeight = 76.0 + 44.0 * textScale;

    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '相关演员',
            style: TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: castRowHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: cast.length,
              separatorBuilder: (_, _) => const SizedBox(width: 18),
              itemBuilder: (context, index) {
                final member = cast[index];
                final profileUrl = _resolveProfileUrl(member.profileUrl);
                return SizedBox(
                  width: 72,
                  child: Column(
                    children: [
                      ClipOval(
                        child: SizedBox(
                          width: 64,
                          height: 64,
                          child: profileUrl == null
                              ? Container(
                                  color: FilmlyPalette.surfaceStrong,
                                  child: const Icon(
                                    Icons.person_rounded,
                                    color: FilmlyPalette.textMuted,
                                    size: 30,
                                  ),
                                )
                              : FilmlyNetworkImage(
                                  imageUrl: profileUrl,
                                  fit: BoxFit.cover,
                                  width: 64,
                                  height: 64,
                                  memCacheWidth: _avatarMemCacheWidth,
                                  errorWidget: (_, _, _) => Container(
                                    color: FilmlyPalette.surfaceStrong,
                                    child: const Icon(
                                      Icons.person_rounded,
                                      color: FilmlyPalette.textMuted,
                                      size: 30,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        member.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: FilmlyPalette.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (member.character.isNotEmpty)
                        Text(
                          member.character,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: FilmlyPalette.textMuted,
                            fontSize: 11,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusBanner({
    required Key buttonKey,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '相关演员',
            style: TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 12),
          FilmlyTapScale(
            key: buttonKey,
            onTap: onTap,
            pressedScale: 0.98,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 11,
              ),
              decoration: BoxDecoration(
                color: FilmlyPalette.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: FilmlyPalette.divider),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: FilmlyPalette.accent),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: const TextStyle(
                      color: FilmlyPalette.textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 详情页「相关推荐」横向海报列表：同题材/高分影片智能推荐，桌面与 iOS 双端对齐。
class _RelatedRecommendationsRow extends ConsumerWidget {
  const _RelatedRecommendationsRow({required this.mediaId});

  final String mediaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final related =
        ref.watch(relatedMediaProvider(mediaId)).asData?.value ?? const [];
    if (related.isEmpty) return const SizedBox.shrink();

    final isMobile = PlatformCapabilities.isMobile;
    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 2.0);
    final cardWidth = isMobile ? 116.0 : 134.0;
    final rowHeight =
        (isMobile ? 174.0 : 200.0) + 46.0 * textScale;

    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '相关推荐',
            style: TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: rowHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: related.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (context, index) {
                final item = related[index];
                final relatedHeroTag = FilmlyImageCache.posterHeroTag(
                  item.id,
                  scope: 'detail_related_$mediaId',
                );
                return SizedBox(
                  width: cardWidth,
                  child: MediaPosterCard(
                    key: Key('detail_related_card_${item.id}'),
                    media: item,
                    heroTag: relatedHeroTag,
                    onTap: () => context.push(
                      mediaDetailLocation(item.id),
                      extra: relatedHeroTag,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

enum _FilterType { all, movie, tv }

/// 修正匹配与重新智能识别元数据 Dialog
class _ReMatchDialog extends ConsumerStatefulWidget {
  const _ReMatchDialog({required this.media, this.asBottomSheet = false});

  final Media media;
  final bool asBottomSheet;

  @override
  ConsumerState<_ReMatchDialog> createState() => _ReMatchDialogState();
}

class _ReMatchDialogState extends ConsumerState<_ReMatchDialog> {
  late final TextEditingController _searchController;
  late _FilterType _selectedType;
  List<TmdbSearchResult> _results = [];
  bool _isLoading = false;
  bool _isMatching = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(text: widget.media.title);
    _selectedType = switch (widget.media.type) {
      MediaType.movie => _FilterType.movie,
      MediaType.tv => _FilterType.tv,
      _ => _FilterType.all,
    };
    // 首次进入自动加载一次搜索
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _performSearch();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _performSearch() async {
    final config = ref.read(configProvider).asData?.value;
    if (config == null || config.tmdbApiKey.isEmpty) {
      return;
    }

    final query = _searchController.text.trim();
    if (query.isEmpty) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final tmdbService = ref.read(tmdbMetadataProvider);
      final searchType = switch (_selectedType) {
        _FilterType.movie => MediaType.movie,
        _FilterType.tv => MediaType.tv,
        _FilterType.all => null,
      };

      final items = await tmdbService.searchAll(
        query,
        config.tmdbApiKey,
        type: searchType,
      );

      if (mounted) {
        setState(() {
          _results = items;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage = '搜索出错：$e';
        });
      }
    }
  }

  Future<void> _applyMatch(TmdbSearchResult result) async {
    final config = ref.read(configProvider).asData?.value;
    if (config == null || config.tmdbApiKey.isEmpty) return;

    setState(() {
      _isMatching = true;
    });

    try {
      final syncService = ref.read(libraryMetadataSyncProvider);
      final success = await syncService.manualMatch(
        mediaId: widget.media.id,
        tmdbId: result.id,
        type: result.type,
        apiKey: config.tmdbApiKey,
      );

      if (mounted) {
        if (success) {
          // 重新拉取状态以驱动界面刷新
          ref.invalidate(mediaByIdProvider(widget.media.id));
          ref.invalidate(episodesByShowProvider(widget.media.id));
          ref.invalidate(seasonEpisodesProvider);
          ref.invalidate(castProvider(widget.media.id));
          invalidateLibraryViews(ref);

          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已成功重新匹配为《${result.title}》'),
              backgroundColor: FilmlyPalette.accent,
            ),
          );
          Navigator.of(context).pop();
        } else {
          setState(() {
            _isMatching = false;
            _errorMessage = '匹配失败，无法获取影片详情。';
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isMatching = false;
          _errorMessage = '匹配过程发生异常：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(configProvider).asData?.value;
    final hasApiKey = config != null && config.tmdbApiKey.isNotEmpty;

    final body = Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.asBottomSheet) ...[
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: FilmlyPalette.surfaceStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
            // 头部
            Row(
              children: [
                const Icon(
                  Icons.auto_fix_high_rounded,
                  color: FilmlyPalette.accent,
                  size: 22,
                ),
                const SizedBox(width: 8),
                const Text(
                  '修正影片匹配',
                  style: TextStyle(
                    color: FilmlyPalette.textPrimary,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.close_rounded, size: 20),
                  color: FilmlyPalette.textSecondary,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 12),

            if (!hasApiKey) ...[
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.vpn_key_rounded,
                        size: 44,
                        color: FilmlyPalette.textMuted,
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        '未配置 TMDB API 密钥',
                        style: TextStyle(
                          color: FilmlyPalette.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        '请先前往设置配置 TMDB API Key',
                        style: TextStyle(
                          color: FilmlyPalette.textSecondary,
                          fontSize: 13,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 18),
                      FilmlyGlassButton(
                        label: '去设置',
                        icon: Icons.settings_rounded,
                        accent: true,
                        onTap: () {
                          Navigator.of(context).pop();
                          context.push('/config');
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ] else ...[
              // 搜索与类型过滤
              Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: FilmlyPalette.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: FilmlyPalette.divider),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.search_rounded,
                            color: FilmlyPalette.textMuted,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              key: const Key('re-match_search_input'),
                              controller: _searchController,
                              style: const TextStyle(
                                color: FilmlyPalette.textPrimary,
                                fontSize: 13.5,
                              ),
                              decoration: const InputDecoration(
                                border: InputBorder.none,
                                hintText: '输入影片名字搜索...',
                                hintStyle: TextStyle(
                                  color: FilmlyPalette.textMuted,
                                  fontSize: 13.5,
                                ),
                                isCollapsed: true,
                              ),
                              onSubmitted: (_) => _performSearch(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilmlyGlassButton(
                    key: const Key('re-match_search_button'),
                    label: '搜索',
                    accent: true,
                    height: 40,
                    onTap: _performSearch,
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // 类型选择 tabs
              Row(
                children: [
                  _tabButton('全部', _FilterType.all),
                  const SizedBox(width: 8),
                  _tabButton('电影', _FilterType.movie),
                  const SizedBox(width: 8),
                  _tabButton('电视剧', _FilterType.tv),
                ],
              ),
              const SizedBox(height: 14),

              if (_errorMessage != null) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    _errorMessage!,
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],

              // 搜索结果
              Expanded(
                child: _isLoading
                    ? const Center(child: FilmlyLoadingIndicator())
                    : _results.isEmpty
                    ? const Center(
                        child: Text(
                          '未找到匹配条目，请修改关键字重新检索。',
                          style: TextStyle(
                            color: FilmlyPalette.textMuted,
                            fontSize: 13.5,
                          ),
                        ),
                      )
                    : ListView.separated(
                        physics: const BouncingScrollPhysics(),
                        itemCount: _results.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final item = _results[index];
                          return _ResultCard(
                            key: Key('re-match_result_$index'),
                            result: item,
                            onTap: () => _applyMatch(item),
                          );
                        },
                      ),
              ),
            ],
          ],
        ),

        // 锁定加载蒙层
        if (_isMatching)
          Positioned.fill(
            child: Container(
              color: Colors.white.withValues(alpha: 0.85),
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilmlyLoadingIndicator(),
                    SizedBox(height: 16),
                    Text(
                      '正在同步更新影片元数据...',
                      style: TextStyle(
                        color: FilmlyPalette.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );

    if (widget.asBottomSheet) {
      return Container(
        decoration: const BoxDecoration(
          color: FilmlyPalette.card,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
            child: body,
          ),
        ),
      );
    }

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: FilmlyGlassPanel(
        width: 620,
        height: 540,
        borderRadius: BorderRadius.circular(16),
        color: Colors.white,
        padding: const EdgeInsets.all(24),
        child: body,
      ),
    );
  }

  Widget _tabButton(String label, _FilterType type) {
    final selected = _selectedType == type;
    return GestureDetector(
      onTap: () {
        if (_selectedType != type) {
          setState(() {
            _selectedType = type;
          });
          _performSearch();
        }
      },
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: selected
              ? FilmlyPalette.accent.withValues(alpha: 0.12)
              : FilmlyPalette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? FilmlyPalette.accent : FilmlyPalette.divider,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: selected
                  ? FilmlyPalette.accent
                  : FilmlyPalette.textSecondary,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}

/// 重新匹配结果卡片，支持 Hover 高亮及平滑上浮动画
class _ResultCard extends StatefulWidget {
  const _ResultCard({super.key, required this.result, required this.onTap});

  final TmdbSearchResult result;
  final VoidCallback onTap;

  @override
  State<_ResultCard> createState() => _ResultCardState();
}

class _ResultCardState extends State<_ResultCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final typeLabel = widget.result.type == MediaType.movie ? '电影' : '电视剧';
    final typeColor = widget.result.type == MediaType.movie
        ? const Color(0xFF2F6BFF)
        : const Color(0xFF9D8CFF);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeInOutCubic,
          transform: Matrix4.translationValues(0, _hovered ? -3 : 0, 0),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _hovered
                ? FilmlyPalette.surfaceStrong
                : FilmlyPalette.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _hovered ? FilmlyPalette.accent : FilmlyPalette.divider,
            ),
            boxShadow: _hovered
                ? [
                    const BoxShadow(
                      color: Color(0x0C000000),
                      blurRadius: 10,
                      offset: Offset(0, 4),
                    ),
                  ]
                : [],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 海报小图
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 44,
                  height: 66,
                  child: widget.result.posterPath != null
                      ? FilmlyNetworkImage(
                          imageUrl: widget.result.posterPath!,
                          fit: BoxFit.cover,
                          width: 44,
                          height: 66,
                          memCacheWidth: 180,
                          errorWidget: (_, _, _) => Container(
                            color: Colors.white.withValues(alpha: 0.1),
                            child: const Icon(
                              Icons.movie_rounded,
                              color: FilmlyPalette.textMuted,
                              size: 20,
                            ),
                          ),
                        )
                      : Container(
                          color: Colors.white.withValues(alpha: 0.1),
                          child: const Icon(
                            Icons.movie_rounded,
                            color: FilmlyPalette.textMuted,
                            size: 20,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 14),

              // 右侧元数据
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.result.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: FilmlyPalette.textPrimary,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),

                        // 类型标签
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: typeColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            typeLabel,
                            style: TextStyle(
                              color: typeColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),

                    // 年份
                    Text(
                      widget.result.releaseDate.length >= 4
                          ? widget.result.releaseDate.substring(0, 4)
                          : '未知年份',
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 6),

                    // 简介
                    Text(
                      widget.result.overview.isNotEmpty
                          ? widget.result.overview
                          : '暂无该影片简介数据。',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: FilmlyPalette.textSecondary,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
