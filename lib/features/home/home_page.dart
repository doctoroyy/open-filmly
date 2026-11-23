import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/image/filmly_image_cache.dart';
import '../../core/platform/open_player.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../data/models/continue_watching_item.dart';
import '../../data/models/library_shelf.dart';
import '../../data/models/media.dart';
import '../../providers/data_providers.dart';
import '../../providers/smb_providers.dart';
import '../../services/purchase/pro_entitlement_service.dart';
import '../../widgets/filmly_design.dart';
import '../../widgets/global_search.dart';
import '../../widgets/media_poster_card.dart';
import '../player/player_page.dart';

/// 首页媒体库视图，参考 iOS 版网易爆米花：
/// 顶部大标题 + 快捷分类胶囊 + 16:9 续播横滑 + 2:3 海报墙分组，支持下拉刷新。
enum HomeTab { overview, movies, tv, recent }

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key, this.initialTab = HomeTab.overview});

  /// 保留路由兼容性；首页采用单页纵向滚动信息流。
  final HomeTab initialTab;

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  bool _refreshing = false;

  Future<void> _resumeMedia(Media media, {Duration? startAt}) async {
    try {
      await withPlayerLaunchLoading(context, () async {
        final source = await ref
            .read(playbackSourceResolverProvider)
            .resolve(media);
        if (!mounted) return;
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
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('播放失败：$error')));
    }
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final config = await ref.read(configProvider.future);
      final aiEntitled = ref.read(proEntitlementProvider).isUnlocked;
      final result = await ref
          .read(libraryAutoScanProvider)
          .run(config, aiEntitled: aiEntitled);
      invalidateLibraryViews(ref);
      if (!mounted) return;
      final parts = <String>[
        if (result.importedItems > 0) '新增 ${result.importedItems}',
        if (result.enrichedItems > 0) '匹配 ${result.enrichedItems}',
        if (result.retitledItems > 0) '整理 ${result.retitledItems}',
      ];
      final message = parts.isEmpty
          ? (config.tmdbApiKey.isEmpty
                ? '已刷新（未配置 TMDB Key，无法自动匹配海报）'
                : '已刷新，暂无需要匹配的条目')
          : '刷新完成：${parts.join(' · ')}';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('刷新失败：$e')));
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);

    final countsState = ref.watch(
      libraryCountsProvider.select(
        (a) => (
          isInitialLoading: a.isLoading && !a.hasValue,
          total: (a.asData?.value ?? const <MediaType, int>{}).values.fold<int>(
            0,
            (s, v) => s + v,
          ),
        ),
      ),
    );
    final shelfCounts = ref.watch(
      libraryShelfCountsProvider.select(
        (a) => a.asData?.value ?? const <LibraryShelf, int>{},
      ),
    );
    final continueItems = ref.watch(
      continueWatchingProvider.select(
        (a) => a.asData?.value ?? const <ContinueWatchingItem>[],
      ),
    );
    final favorites = ref.watch(
      favoritesProvider.select((a) => a.asData?.value ?? const <Media>[]),
    );
    final movies = ref.watch(
      featuredMoviesProvider.select((a) => a.asData?.value ?? const <Media>[]),
    );
    final tv = ref.watch(
      featuredTvProvider.select((a) => a.asData?.value ?? const <Media>[]),
    );
    final recent = (continueItems.isEmpty && movies.isEmpty && tv.isEmpty)
        ? ref.watch(
            recentMediaProvider.select(
              (a) => a.asData?.value ?? const <Media>[],
            ),
          )
        : const <Media>[];

    // 首次冷启动数据库尚未返回前展示轻盈加载态，避免误闪「空库引导页」。
    final isInitialLoading = countsState.isInitialLoading;
    final total = countsState.total;
    final movieShelfCount = shelfCounts[LibraryShelf.movie] ?? movies.length;
    final tvShelfCount = shelfCounts[LibraryShelf.tv] ?? tv.length;

    return SafeArea(
      bottom: !PlatformCapabilities.isIOS,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _TopBar(
            totalCount: total,
            refreshing: _refreshing,
            onSearch: () {
              if (Platform.isIOS || Platform.isAndroid) {
                context.go('/search');
              } else {
                GlobalSearch.show(context);
              }
            },
            onRefresh: _refresh,
            onSources: () => context.go('/sources'),
            onSettings: () => context.push('/config'),
          ),
          Expanded(
            child: isInitialLoading
                ? const Center(child: FilmlyLoadingIndicator())
                : total == 0
                ? _emptyLibrary(context, isMobile)
                : RefreshIndicator.adaptive(
                    onRefresh: _refresh,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(
                        parent: BouncingScrollPhysics(),
                      ),
                      padding: EdgeInsets.only(
                        top: 4,
                        bottom: FilmlyMetrics.bottomScrollClearance(isMobile),
                      ),
                      children: [
                        if (isMobile)
                          RepaintBoundary(
                            child: _QuickCategoryStrip(
                              hPad: hPad,
                              shelfCounts: shelfCounts,
                              favoriteCount: favorites.length,
                            ),
                          ),
                        if (continueItems.isNotEmpty)
                          RepaintBoundary(
                            child: _ContinueShelf(
                              items: continueItems,
                              hPad: hPad,
                              isMobile: isMobile,
                              onTap: (item) => _resumeMedia(
                                item.media,
                                startAt: item.progress.position,
                              ),
                              onDetail: (item) => context.push(
                                mediaDetailLocation(item.media.id),
                              ),
                              onMore: () => context.push('/recent'),
                            ),
                          ),
                        if (favorites.isNotEmpty)
                          RepaintBoundary(
                            child: _PosterShelf(
                              title: '收藏',
                              heroScope: 'home_fav',
                              items: favorites,
                              hPad: hPad,
                              isMobile: isMobile,
                              moreLabel: '全部 ${favorites.length}',
                              onMore: () => context.push('/favorites'),
                            ),
                          ),
                        if (movies.isNotEmpty)
                          RepaintBoundary(
                            child: _PosterShelf(
                              title: '电影',
                              heroScope: 'home_movies',
                              items: movies,
                              hPad: hPad,
                              isMobile: isMobile,
                              moreLabel: '全部 $movieShelfCount',
                              onMore: () => context.push('/movies'),
                            ),
                          ),
                        if (tv.isNotEmpty)
                          RepaintBoundary(
                            child: _PosterShelf(
                              title: '电视剧',
                              heroScope: 'home_tv',
                              items: tv,
                              hPad: hPad,
                              isMobile: isMobile,
                              moreLabel: '全部 $tvShelfCount',
                              onMore: () => context.push('/tv'),
                            ),
                          ),
                        if (continueItems.isEmpty &&
                            movies.isEmpty &&
                            tv.isEmpty &&
                            recent.isNotEmpty)
                          RepaintBoundary(
                            child: _PosterShelf(
                              title: '最近添加',
                              heroScope: 'home_recent',
                              items: recent,
                              hPad: hPad,
                              isMobile: isMobile,
                              moreLabel: '',
                              onMore: null,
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

  Widget _emptyLibrary(BuildContext context, bool isMobile) {
    return Center(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          28,
          0,
          28,
          isMobile ? 84 : 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.14),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: const FilmlyBrandIcon(size: 76, borderRadius: 20),
            ),
            const SizedBox(height: 22),
            const Text(
              '开始构建你的影视库',
              style: TextStyle(
                color: FilmlyPalette.textPrimary,
                fontSize: 21,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              '添加 NAS、WebDAV 或本地目录后，系统将自动整理并生成高清海报墙。',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: FilmlyPalette.textSecondary,
                fontSize: 14,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 24),
            FilmlyGlassButton(
              label: '添加来源',
              icon: Icons.add_rounded,
              accent: true,
              height: 46,
              radius: 14,
              padding: const EdgeInsets.symmetric(horizontal: 24),
              onTap: () => context.go('/sources'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶部栏：左侧大标题（含移动端影片数微提示），右侧圆形玻璃操作按钮。
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.totalCount,
    required this.refreshing,
    required this.onSearch,
    required this.onRefresh,
    required this.onSources,
    required this.onSettings,
  });

  final int totalCount;
  final bool refreshing;
  final VoidCallback onSearch;
  final VoidCallback onRefresh;
  final VoidCallback onSources;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final isMac = Theme.of(context).platform == TargetPlatform.macOS;
    final isMobile = Platform.isIOS || Platform.isAndroid;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isMobile ? 16 : 28,
        isMac ? 34 : (isMobile ? 12 : 18),
        isMobile ? 16 : 24,
        8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isMobile ? '媒体库' : '首页',
                style: TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: isMobile ? 30 : 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: isMobile ? -0.9 : -0.4,
                  height: 1.1,
                ),
              ),
              if (isMobile && totalCount > 0) ...[
                const SizedBox(height: 2),
                Text(
                  '已整理 $totalCount 部影音',
                  style: const TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
          const Spacer(),
          if (!isMobile) ...[
            _circleButton(
              context,
              Icons.search_rounded,
              onSearch,
              tooltip: '搜索 (⌘F)',
              key: const Key('home_search_button'),
            ),
            const SizedBox(width: 10),
          ],
          _circleButton(
            context,
            Icons.refresh_rounded,
            refreshing ? null : onRefresh,
            tooltip: '刷新媒体库',
            spinning: refreshing,
            key: const Key('home_refresh_button'),
          ),
          const SizedBox(width: 10),
          _circleButton(
            context,
            Icons.add_rounded,
            onSources,
            tooltip: '添加来源',
            key: const Key('home_add_source_button'),
          ),
        ],
      ),
    );
  }

  Widget _circleButton(
    BuildContext context,
    IconData icon,
    VoidCallback? onTap, {
    required String tooltip,
    bool spinning = false,
    Key? key,
  }) {
    final isMobile = PlatformCapabilities.isMobile;
    if (spinning) {
      return Tooltip(
        message: tooltip,
        child: Container(
          key: key,
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: FilmlyPalette.card,
            shape: BoxShape.circle,
            border: isMobile
                ? null
                : Border.all(
                    color: FilmlyPalette.borderSubtle,
                    width: FilmlyPalette.cardBorderWidth,
                  ),
            boxShadow: isMobile ? FilmlyPalette.cardShadow : null,
          ),
          child: const Center(child: FilmlyLoadingIndicator(radius: 8.5)),
        ),
      );
    }
    return Tooltip(
      message: tooltip,
      child: FilmlyTapScale(
        onTap: onTap,
        pressedScale: 0.92,
        child: Container(
          key: key,
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: FilmlyPalette.card,
            shape: BoxShape.circle,
            border: isMobile
                ? null
                : Border.all(
                    color: FilmlyPalette.borderSubtle,
                    width: FilmlyPalette.cardBorderWidth,
                  ),
            boxShadow: isMobile
                ? const [
                    BoxShadow(
                      color: Color(0x0B000000),
                      blurRadius: 8,
                      offset: Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Icon(
            icon,
            color: onTap != null
                ? FilmlyPalette.textPrimary
                : FilmlyPalette.textMuted,
            size: 19,
          ),
        ),
      ),
    );
  }
}

/// 移动端快捷分类胶囊栏（参考 iOS 网易爆米花顶部分类直达）。
class _QuickCategoryStrip extends StatelessWidget {
  const _QuickCategoryStrip({
    required this.hPad,
    required this.shelfCounts,
    required this.favoriteCount,
  });

  final double hPad;
  final Map<LibraryShelf, int> shelfCounts;
  final int favoriteCount;

  @override
  Widget build(BuildContext context) {
    final items = <({
      String label,
      IconData icon,
      String path,
      int count,
      Color tint,
    })>[
      (
        label: '电影',
        icon: Icons.movie_rounded,
        path: '/movies',
        count: shelfCounts[LibraryShelf.movie] ?? 0,
        tint: const Color(0xFF007AFF),
      ),
      (
        label: '电视剧',
        icon: Icons.tv_rounded,
        path: '/tv',
        count: shelfCounts[LibraryShelf.tv] ?? 0,
        tint: const Color(0xFF5856D6),
      ),
      (
        label: '动漫',
        icon: Icons.animation_rounded,
        path: '/anime',
        count: shelfCounts[LibraryShelf.anime] ?? 0,
        tint: const Color(0xFFFF6B35),
      ),
      (
        label: '纪录片',
        icon: Icons.menu_book_rounded,
        path: '/documentary',
        count: shelfCounts[LibraryShelf.documentary] ?? 0,
        tint: const Color(0xFF34C759),
      ),
      (
        label: '综艺',
        icon: Icons.live_tv_rounded,
        path: '/variety',
        count: shelfCounts[LibraryShelf.variety] ?? 0,
        tint: const Color(0xFFAF52DE),
      ),
      (
        label: '收藏',
        icon: Icons.favorite_rounded,
        path: '/favorites',
        count: favoriteCount,
        tint: const Color(0xFFFF3B30),
      ),
    ];

    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 4),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final item = items[index];
          return FilmlyTapScale(
            pressedScale: 0.95,
            onTap: () {
              HapticFeedback.selectionClick();
              context.push(item.path);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: FilmlyPalette.card,
                borderRadius: BorderRadius.circular(18),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x05000000),
                    blurRadius: 6,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(item.icon, size: 15, color: item.tint),
                  const SizedBox(width: 6),
                  Text(
                    item.label,
                    style: const TextStyle(
                      color: FilmlyPalette.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (item.count > 0) ...[
                    const SizedBox(width: 4),
                    Text(
                      '${item.count}',
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 分组标题栏，带「全部 N >」入口。
class _ShelfHeader extends StatelessWidget {
  const _ShelfHeader({
    required this.title,
    required this.hPad,
    this.moreLabel,
    this.onMore,
  });

  final String title;
  final double hPad;
  final String? moreLabel;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 18, hPad, 11),
      child: Row(
        children: [
          Text(
            title,
            style: const TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 19,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.35,
            ),
          ),
          const Spacer(),
          if (onMore != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onMore,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      moreLabel ?? '全部',
                      style: const TextStyle(
                        color: FilmlyPalette.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: FilmlyPalette.textMuted,
                      size: 18,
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

/// 16:9 最近播放（继续观看）横向卡片流。
class _ContinueShelf extends StatelessWidget {
  const _ContinueShelf({
    required this.items,
    required this.hPad,
    required this.isMobile,
    required this.onTap,
    required this.onDetail,
    required this.onMore,
  });

  final List<ContinueWatchingItem> items;
  final double hPad;
  final bool isMobile;
  final void Function(ContinueWatchingItem) onTap;
  final void Function(ContinueWatchingItem) onDetail;
  final VoidCallback onMore;

  Future<void> _showQuickMenu(
    BuildContext context,
    ContinueWatchingItem item,
  ) async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (sheetContext) => CupertinoActionSheet(
        title: Text(item.media.title),
        actions: [
          CupertinoActionSheetAction(
            isDefaultAction: true,
            onPressed: () {
              Navigator.of(sheetContext).pop();
              onTap(item);
            },
            child: const Text('继续播放'),
          ),
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.of(sheetContext).pop();
              onDetail(item);
            },
            child: const Text('查看影片详情'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(sheetContext).pop(),
          child: const Text('取消'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cardWidth = isMobile ? 248.0 : 278.0;
    final shelfHeight = isMobile ? 180.0 : 198.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ShelfHeader(
          title: '最近播放',
          hPad: hPad,
          moreLabel: '全部 ${items.length}',
          onMore: onMore,
        ),
        SizedBox(
          height: shelfHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: hPad),
            itemCount: items.length,
            separatorBuilder: (_, _) => SizedBox(width: isMobile ? 12 : 16),
            itemBuilder: (context, index) => _ContinueCard(
              item: items[index],
              width: cardWidth,
              onTap: () => onTap(items[index]),
              onLongPress: () => _showQuickMenu(context, items[index]),
            ),
          ),
        ),
      ],
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.item,
    required this.width,
    required this.onTap,
    this.onLongPress,
  });

  final ContinueWatchingItem item;
  final double width;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final media = item.media;
    final fraction = item.progress.fractionWatched.clamp(0.0, 1.0);

    return FilmlyTapScale(
      onTap: onTap,
      onLongPress: onLongPress,
      pressedScale: 0.97,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(13),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.14),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(13),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _thumb(media),
                      // 底部柔和暗色渐变，保障播放按钮与进度文字可读性。
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.05),
                                Colors.black.withValues(alpha: 0.58),
                              ],
                              stops: const [0.0, 0.52, 1.0],
                            ),
                          ),
                        ),
                      ),
                      // 左下角精致续播图标
                      Positioned(
                        left: 10,
                        bottom: 12,
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.92),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            color: FilmlyPalette.primary,
                            size: 20,
                          ),
                        ),
                      ),
                      // 右下角进度标签
                      Positioned(
                        right: 10,
                        bottom: 14,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            item.progress.progressLabel,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      // 底部播放进度条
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
              ),
            ),
            const SizedBox(height: 8),
            Text(
              media.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: FilmlyPalette.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _thumb(Media media) {
    return _image(
      media.backdropPath,
      media,
      fallback: () => _image(media.posterPath, media),
    );
  }

  Widget _image(String? path, Media media, {Widget Function()? fallback}) {
    final value = path?.trim() ?? '';
    if (value.isEmpty) return fallback?.call() ?? _placeholder(media);

    final networkUrl = FilmlyImageCache.networkUrl(
      value,
      size: TmdbImageSize.w780,
    );
    if (networkUrl != null) {
      return FilmlyNetworkImage(
        imageUrl: networkUrl,
        fit: BoxFit.cover,
        memCacheWidth: FilmlyImageCache.backdropThumbCacheWidth,
        placeholder: (_, _) => _placeholder(media),
        errorWidget: (_, _, _) => fallback?.call() ?? _placeholder(media),
      );
    }

    final file = File(value);
    if (file.existsSync()) {
      return Image.file(
        file,
        fit: BoxFit.cover,
        cacheWidth: FilmlyImageCache.backdropThumbCacheWidth,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => fallback?.call() ?? _placeholder(media),
      );
    }

    return fallback?.call() ?? _placeholder(media);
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
        size: 34,
      ),
    );
  }
}

/// 2:3 海报横向书架。
class _PosterShelf extends StatelessWidget {
  const _PosterShelf({
    required this.title,
    required this.heroScope,
    required this.items,
    required this.hPad,
    required this.isMobile,
    required this.moreLabel,
    required this.onMore,
  });

  final String title;
  final String heroScope;
  final List<Media> items;
  final double hPad;
  final bool isMobile;
  final String moreLabel;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final cardWidth = isMobile ? 114.0 : 136.0;
    final shelfHeight = isMobile ? 216.0 : 244.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ShelfHeader(
          title: title,
          hPad: hPad,
          moreLabel: moreLabel.isEmpty ? null : moreLabel,
          onMore: onMore,
        ),
        SizedBox(
          height: shelfHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: hPad),
            itemCount: items.length,
            separatorBuilder: (_, _) => SizedBox(width: isMobile ? 12 : 16),
            itemBuilder: (context, index) {
              final media = items[index];
              final heroTag = FilmlyImageCache.posterHeroTag(
                media.id,
                scope: heroScope,
              );
              return SizedBox(
                width: cardWidth,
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
          ),
        ),
      ],
    );
  }
}
