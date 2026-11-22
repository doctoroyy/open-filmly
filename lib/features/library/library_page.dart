import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/image/filmly_image_cache.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../data/models/library_shelf.dart';
import '../../data/models/media.dart';
import '../../data/models/media_library_query.dart';
import '../../providers/data_providers.dart';
import '../../widgets/filmly_design.dart';
import '../../widgets/filmly_error_state.dart';
import '../../widgets/media_poster_card.dart';
import '../../widgets/responsive_media_grid.dart';

/// 分类海报墙页面：支持页内搜索与排序，移动端采用 iOS 网易爆米花三列紧凑海报墙。
class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key, this.type, this.shelf, this.customTitle})
    : assert(
        type != null || shelf != null,
        'LibraryPage requires type and/or shelf',
      );

  final MediaType? type;
  final LibraryShelf? shelf;
  final String? customTitle;

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  final _searchController = TextEditingController();
  String _searchTerm = '';
  MediaSort _sort = MediaSort.title;

  String get _title =>
      widget.customTitle ??
      widget.shelf?.label ??
      switch (widget.type) {
        MediaType.movie => '电影',
        MediaType.tv => '剧集',
        MediaType.unknown => '未分类',
        null => '媒体库',
      };

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _goBack(BuildContext context) {
    if (Navigator.of(context).canPop()) {
      context.pop();
      return;
    }
    context.go('/');
  }

  MediaLibraryQuery get _query => MediaLibraryQuery(
    type: widget.type,
    shelf: widget.shelf,
    searchTerm: _searchTerm,
    sort: _sort,
  );

  @override
  Widget build(BuildContext context) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final query = _query;
    final async = ref.watch(mediaBrowseProvider(query));
    final itemCount = async.asData?.value.length;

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
                  onTap: () => _goBack(context),
                ),
                title: _title,
                subtitle: itemCount == null ? '正在整理内容' : '共 $itemCount 部',
              ),
              SizedBox(height: isMobile ? 14 : 22),
              _controls(context, isMobile),
              SizedBox(height: isMobile ? 14 : 20),
              Expanded(
                child: async.when(
                  loading: () =>
                      const Center(child: FilmlyLoadingIndicator()),
                  error: (e, _) => FilmlyErrorState(
                    message: '加载失败：$e',
                    onRetry: () => ref.invalidate(mediaBrowseProvider(query)),
                  ),
                  data: (items) {
                    if (items.isEmpty) {
                      return _searchTerm.trim().isEmpty
                          ? _emptyLibrary(context)
                          : _emptySearch(context);
                    }
                    return _results(context, items, isMobile);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickSortMobile(BuildContext context) async {
    HapticFeedback.selectionClick();
    final picked = await showCupertinoModalPopup<MediaSort>(
      context: context,
      builder: (sheetContext) => CupertinoActionSheet(
        title: const Text('排序方式'),
        actions: [
          for (final sort in MediaSort.values)
            CupertinoActionSheetAction(
              isDefaultAction: sort == _sort,
              onPressed: () => Navigator.of(sheetContext).pop(sort),
              child: Text(sort == _sort ? '${sort.label} ✓' : sort.label),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(sheetContext).pop(),
          child: const Text('取消'),
        ),
      ),
    );
    if (picked != null && picked != _sort && mounted) {
      setState(() => _sort = picked);
    }
  }

  Widget _controls(BuildContext context, bool isMobile) {
    final searchField = FilmlySearchField(
      controller: _searchController,
      hintText: '搜索$_title...',
      onChanged: (value) => setState(() => _searchTerm = value),
      value: _searchTerm,
    );
    final Widget sortField = isMobile
        ? FilmlyTapScale(
            onTap: () => _pickSortMobile(context),
            pressedScale: 0.95,
            child: Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: FilmlyPalette.card,
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: FilmlyPalette.divider),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.sort_rounded,
                    color: FilmlyPalette.textSecondary,
                    size: 16,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _sort.label,
                    style: const TextStyle(
                      color: FilmlyPalette.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          )
        : Container(
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: FilmlyPalette.card,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: FilmlyPalette.divider),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<MediaSort>(
                value: _sort,
                isDense: true,
                dropdownColor: FilmlyPalette.card,
                borderRadius: BorderRadius.circular(14),
                style: const TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
                icon: const Icon(
                  Icons.keyboard_arrow_down_rounded,
                  color: FilmlyPalette.textSecondary,
                  size: 18,
                ),
                items: MediaSort.values
                    .map(
                      (sort) =>
                          DropdownMenuItem(value: sort, child: Text(sort.label)),
                    )
                    .toList(growable: false),
                onChanged: (value) {
                  if (value != null) setState(() => _sort = value);
                },
              ),
            ),
          );

    return Row(
      children: [
        Expanded(child: searchField),
        SizedBox(width: isMobile ? 8 : 14),
        sortField,
      ],
    );
  }

  Widget _results(BuildContext context, List<Media> items, bool isMobile) {
    final hasSearch = _searchTerm.trim().isNotEmpty;
    final grid = ResponsiveMediaGrid(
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
          scope: 'library',
        );
        return RepaintBoundary(
          child: MediaPosterCard(
            key: Key('library_media_${media.title}'),
            media: media,
            heroTag: heroTag,
            onTap: () =>
                context.push(mediaDetailLocation(media.id), extra: heroTag),
          ),
        );
      },
    );
    if (!hasSearch) {
      return grid;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '找到 ${items.length} 部',
          style: const TextStyle(
            color: FilmlyPalette.textMuted,
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 12),
        Expanded(child: grid),
      ],
    );
  }

  Widget _emptyLibrary(BuildContext context) {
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
              Icons.video_library_outlined,
              size: 32,
              color: FilmlyPalette.textMuted,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            '还没有$_title内容',
            style: const TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 19,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '添加来源并扫描后，内容将自动出现',
            style: TextStyle(
              color: FilmlyPalette.textSecondary,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(height: 22),
          FilmlyGlassButton(
            label: '添加来源',
            icon: Icons.add_rounded,
            accent: true,
            onTap: () => context.push('/sources'),
          ),
        ],
      ),
    );
  }

  Widget _emptySearch(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: FilmlyPalette.card,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: FilmlyPalette.divider),
            ),
            child: const Icon(
              Icons.search_off_rounded,
              size: 30,
              color: FilmlyPalette.textMuted,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '未找到 “$_searchTerm” 的相关内容',
            style: const TextStyle(
              color: FilmlyPalette.textSecondary,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}
