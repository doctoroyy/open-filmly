import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../network/filmly_http_client.dart';

/// 海报、剧照与演员头像的长效磁盘与内存缓存辅助工具。
///
/// 默认 [DefaultCacheManager] 仅保存约 200 个对象 30 天，对于媒体库远远不够；
/// 此管理器在磁盘保留 8000 张图片长达一年，并提供统一的分档内存解码宽度、
/// 内存命中同步检测与作用域 Hero tag 构造。
class FilmlyImageCache {
  FilmlyImageCache._();

  static const key = 'openFilmlyImageCache';

  /// 官方 TMDB 图片默认基址。
  static const String defaultTmdbImageBaseUrl = 'https://image.tmdb.org/t/p';

  static String? _customImageBaseUrl;

  /// 当前生效的 TMDB 图片基址（留空时回退官方域名）。
  static String get imageBaseUrl =>
      _customImageBaseUrl ?? defaultTmdbImageBaseUrl;

  /// 归一化校验用户输入的 TMDB 图片镜像基址；为空或不合法时返回 `null`。
  static String? normalizeImageBaseUrl(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  /// 配置全局 TMDB 图片镜像基址（传入空值或非法 URL 时恢复官方默认域名）。
  static void configureImageBaseUrl(String? url) {
    _customImageBaseUrl = normalizeImageBaseUrl(url);
  }

  /// 内存解码宽度固定分档（物理像素 px）。
  ///
  /// 将各种布局宽度 × devicePixelRatio 量化到少量固定档位，避免微小布局差异产生不同
  /// [ResizeImage] key，同时大幅降低解码纹理内存占用。
  static const List<int> decodeWidthBuckets = <int>[
    180,
    360,
    540,
    780,
    1080,
    1440,
  ];

  /// 2:3 海报卡片在列表与详情页共享的统一解码宽度档位（物理像素），
  /// 确保同一张 `w500` 海报在列表货架、网格与详情页命中同一内存缓存条目。
  static const int posterSharedCacheWidth = 540;

  /// 16:9 续播/剧集缩略图共享解码宽度档位（物理像素）。
  static const int backdropThumbCacheWidth = 780;

  /// 详情页顶部横幅大图解码宽度档位（物理像素）。
  static const int heroCoverCacheWidth = 1080;

  static CacheManager? _instance;

  /// 延迟初始化，确保纯单元测试导入本文件时不会触发 path_provider / 平台通道。
  static CacheManager get instance {
    return _instance ??= CacheManager(
      Config(
        key,
        stalePeriod: const Duration(days: 365),
        maxNrOfCacheObjects: 8000,
        repo: JsonCacheInfoRepository(databaseName: key),
        fileService: HttpFileService(httpClient: createFilmlyHttpClient()),
      ),
    );
  }

  /// 将存储的海报/背景路径（完整 URL、本地文件路径或 TMDB 相对路径 `/abc.jpg`）
  /// 解析为网络 URL；若为本地路径或空字符串则返回 `null`。
  ///
  /// 当配置了自定义 TMDB 图片镜像基址时：
  /// - TMDB 相对路径 `/abc.jpg` 会直接拼接到自定义镜像基址；
  /// - 历史库中已保存的 `https://image.tmdb.org/t/p/...` 也会自动重写到自定义镜像基址。
  static String? networkUrl(
    String? path, {
    TmdbImageSize size = TmdbImageSize.w500,
  }) {
    final value = path?.trim() ?? '';
    if (value.isEmpty) return null;
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return _rewriteTmdbImageUrlIfNeeded(value);
    }
    // 仅将单段 TMDB 相对路径（如 `/abc123.jpg`）视为远程路径；
    // 含多段斜杠的绝对路径（如 `/Users/.../poster.jpg`）属于本地文件，返回 null。
    if (value.startsWith('/') &&
        value.length > 1 &&
        !value.substring(1).contains('/')) {
      return '$imageBaseUrl/${size.pathSegment}$value';
    }
    return null;
  }

  static String _rewriteTmdbImageUrlIfNeeded(String url) {
    final custom = _customImageBaseUrl;
    if (custom == null) return url;
    const httpsPrefix = 'https://image.tmdb.org/t/p';
    const httpPrefix = 'http://image.tmdb.org/t/p';
    if (url.startsWith('$httpsPrefix/')) {
      return '$custom${url.substring(httpsPrefix.length)}';
    }
    if (url.startsWith('$httpPrefix/')) {
      return '$custom${url.substring(httpPrefix.length)}';
    }
    return url;
  }

  /// 列表海报与详情小海报统一复用的网络 URL（固定使用 [TmdbImageSize.w500]）。
  static String? posterNetworkUrl(String? path) =>
      networkUrl(path, size: TmdbImageSize.w500);

  /// 按布局逻辑宽度与设备像素比计算并分档量化 `memCacheWidth` / `cacheWidth`（纯函数）。
  ///
  /// - 若 [logicalWidth] 无效（`null`、非有限值或 `<= 0`），返回 [fallbackBucket]。
  /// - 否则计算 `logicalWidth * devicePixelRatio` 并向上匹配 [buckets] 中第一个不小于它的档位；
  ///   超过最大档位时钳制到最大档位。
  static int quantizeCacheWidth(
    double? logicalWidth, {
    double devicePixelRatio = 2.0,
    List<int> buckets = decodeWidthBuckets,
    int fallbackBucket = posterSharedCacheWidth,
  }) {
    assert(buckets.isNotEmpty, 'buckets must not be empty');
    if (logicalWidth == null || !logicalWidth.isFinite || logicalWidth <= 0) {
      return fallbackBucket;
    }
    final safeDpr =
        (!devicePixelRatio.isFinite || devicePixelRatio <= 0)
        ? 1.0
        : devicePixelRatio.clamp(1.0, 4.0);
    final targetPx = (logicalWidth * safeDpr).ceil();
    for (final bucket in buckets) {
      if (targetPx <= bucket) {
        return bucket;
      }
    }
    return buckets.last;
  }

  /// 构造与 [CachedNetworkImage] 内部完全一致的 [ImageProvider]（含 [ResizeImage] 包装），
  /// 用于在 `build` 阶段同步查询 [ImageCache] 命中状态。
  ///
  /// 注意：[CachedNetworkImageProvider] 的 `operator ==` 与 `hashCode` 仅比较
  /// `cacheKey ?? url`、`scale`、`maxHeight`、`maxWidth`，不比较 [cacheManager]，
  /// 因此查询内存缓存 key 时无需实例化 [FilmlyImageCache.instance]（避免在单测环境触发
  /// `path_provider` 平台通道）。
  static ImageProvider<Object> buildNetworkProvider(
    String imageUrl, {
    int? memCacheWidth,
    int? memCacheHeight,
    BaseCacheManager? cacheManager,
  }) {
    final base = CachedNetworkImageProvider(
      imageUrl,
      cacheManager: cacheManager,
    );
    return ResizeImage.resizeIfNeeded(memCacheWidth, memCacheHeight, base);
  }

  /// 同步判断指定 [ImageProvider] 是否已经在 [ImageCache] 中命中（`keepAlive` 或 `live`）。
  ///
  /// 命中时应当跳过淡入动画（`fadeInDuration: Duration.zero`），实现列表↔详情零闪烁瞬时绘制。
  static bool isProviderInMemoryCache(
    ImageProvider<Object> provider, {
    ImageCache? cache,
  }) {
    final targetCache = cache ?? _safePaintingImageCache;
    if (targetCache == null) return false;
    final status = targetCache.statusForKey(provider);
    return status.keepAlive || status.live;
  }

  /// 根据内存缓存命中状态返回淡入时长：已命中返回 [Duration.zero]，未命中返回 [missDuration]。
  static Duration resolveFadeInDuration({
    required bool isMemoryCacheHit,
    Duration missDuration = const Duration(milliseconds: 120),
  }) {
    return isMemoryCacheHit ? Duration.zero : missDuration;
  }

  /// 生成海报 [Hero] tag（纯函数）。
  ///
  /// - [mediaId] 为空时返回空字符串。
  /// - 传入 [scope]（如首页不同货架 `'home_fav'`、`'home_movies'`）时生成带作用域前缀的
  ///   `'poster_<scope>_<mediaId>'`，避免同屏多个货架出现同一部影片导致 Hero tag 冲突报错；
  /// - 未传 [scope] 时生成默认的 `'poster_<mediaId>'`。
  static String posterHeroTag(String mediaId, {String? scope}) {
    final cleanId = mediaId.trim();
    if (cleanId.isEmpty) return '';
    final cleanScope = scope?.trim() ?? '';
    if (cleanScope.isEmpty) {
      return 'poster_$cleanId';
    }
    return 'poster_${cleanScope}_$cleanId';
  }

  static ImageCache? get _safePaintingImageCache {
    try {
      return PaintingBinding.instance.imageCache;
    } catch (_) {
      return null;
    }
  }

  /// 平台通道可用时返回 true（非纯 Dart 单测环境）。
  static bool get _diskCacheAvailable {
    try {
      ServicesBinding.instance;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 预热一组图片 URL 的磁盘缓存（尽力而为，单测或网络异常时静默忽略）。
  static Future<void> precacheUrls(Iterable<String?> urls) async {
    if (!_diskCacheAvailable) return;
    for (final raw in urls) {
      final url = raw?.trim();
      if (url == null || url.isEmpty) continue;
      if (!url.startsWith('http://') && !url.startsWith('https://')) continue;
      try {
        await instance.downloadFile(url);
      } catch (_) {
        // 网络波动时忽略，UI 会优雅降级到占位图。
      }
    }
  }

  static Future<void> emptyCache() async {
    if (!_diskCacheAvailable) return;
    await instance.emptyCache();
  }
}

enum TmdbImageSize {
  w185('w185'),
  w342('w342'),
  w500('w500'),
  w780('w780'),
  w1280('w1280'),
  original('original');

  const TmdbImageSize(this.pathSegment);
  final String pathSegment;
}

/// 统一封装的 [CachedNetworkImage]：
/// 1. 绑定长效磁盘缓存 [FilmlyImageCache.instance]；
/// 2. 自动按显式宽度或 [LayoutBuilder] 约束 × `devicePixelRatio` 分档量化 `memCacheWidth`；
/// 3. 同步检查 [PaintingBinding.instance.imageCache]，内存已命中时设置 `fadeInDuration: Duration.zero`
///    并开启 `useOldImageOnUrlChange: true`，彻底消除从详情返回列表时的重新淡入与占位闪烁。
class FilmlyNetworkImage extends StatelessWidget {
  const FilmlyNetworkImage({
    super.key,
    required this.imageUrl,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.width,
    this.height,
    this.placeholder,
    this.errorWidget,
    this.memCacheWidth,
    this.memCacheHeight,
    this.fadeInDuration = const Duration(milliseconds: 120),
  });

  final String imageUrl;
  final BoxFit fit;
  final Alignment alignment;
  final double? width;
  final double? height;
  final PlaceholderWidgetBuilder? placeholder;
  final LoadingErrorWidgetBuilder? errorWidget;
  final int? memCacheWidth;
  final int? memCacheHeight;
  final Duration fadeInDuration;

  bool _hasFiniteWidth(double? value) =>
      value != null && value.isFinite && value > 0;

  @override
  Widget build(BuildContext context) {
    // 若调用方已明确传入 memCacheWidth 或有限的 width，则直接构建，避免多余的 LayoutBuilder。
    if (memCacheWidth != null || _hasFiniteWidth(width)) {
      final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
      final effectiveCacheWidth =
          memCacheWidth ??
          FilmlyImageCache.quantizeCacheWidth(width, devicePixelRatio: dpr);
      return _buildCachedImage(effectiveCacheWidth);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
        final constraintWidth =
            constraints.hasBoundedWidth && constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : null;
        final effectiveCacheWidth = FilmlyImageCache.quantizeCacheWidth(
          constraintWidth,
          devicePixelRatio: dpr,
        );
        return _buildCachedImage(effectiveCacheWidth);
      },
    );
  }

  Widget _buildCachedImage(int effectiveCacheWidth) {
    final provider = FilmlyImageCache.buildNetworkProvider(
      imageUrl,
      memCacheWidth: effectiveCacheWidth,
      memCacheHeight: memCacheHeight,
    );
    final isHit = FilmlyImageCache.isProviderInMemoryCache(provider);
    final effectiveFadeIn = FilmlyImageCache.resolveFadeInDuration(
      isMemoryCacheHit: isHit,
      missDuration: fadeInDuration,
    );

    return CachedNetworkImage(
      imageUrl: imageUrl,
      cacheManager: FilmlyImageCache.instance,
      fit: fit,
      alignment: alignment,
      width: width,
      height: height,
      memCacheWidth: effectiveCacheWidth,
      memCacheHeight: memCacheHeight,
      useOldImageOnUrlChange: true,
      fadeInDuration: effectiveFadeIn,
      fadeOutDuration: Duration.zero,
      placeholderFadeInDuration: Duration.zero,
      placeholder: placeholder,
      errorWidget: errorWidget,
    );
  }
}
