import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/core/image/filmly_image_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FilmlyImageCache.quantizeCacheWidth 分档量化计算', () {
    test('无效或空逻辑宽度时回退到默认海报共享档位', () {
      expect(
        FilmlyImageCache.quantizeCacheWidth(null),
        FilmlyImageCache.posterSharedCacheWidth,
      );
      expect(
        FilmlyImageCache.quantizeCacheWidth(0),
        FilmlyImageCache.posterSharedCacheWidth,
      );
      expect(
        FilmlyImageCache.quantizeCacheWidth(-50),
        FilmlyImageCache.posterSharedCacheWidth,
      );
      expect(
        FilmlyImageCache.quantizeCacheWidth(double.infinity),
        FilmlyImageCache.posterSharedCacheWidth,
      );
      expect(
        FilmlyImageCache.quantizeCacheWidth(double.nan),
        FilmlyImageCache.posterSharedCacheWidth,
      );
    });

    test('按 logicalWidth × devicePixelRatio 向上归入固定档位', () {
      // 44 * 2.0 = 88 -> 180 档
      expect(
        FilmlyImageCache.quantizeCacheWidth(44, devicePixelRatio: 2.0),
        180,
      );
      // 114 * 2.0 = 228 -> 360 档
      expect(
        FilmlyImageCache.quantizeCacheWidth(114, devicePixelRatio: 2.0),
        360,
      );
      // 114 * 3.0 = 342 -> 360 档
      expect(
        FilmlyImageCache.quantizeCacheWidth(114, devicePixelRatio: 3.0),
        360,
      );
      // 160 * 3.0 = 480 -> 540 档
      expect(
        FilmlyImageCache.quantizeCacheWidth(160, devicePixelRatio: 3.0),
        540,
      );
      // 240 * 3.0 = 720 -> 780 档
      expect(
        FilmlyImageCache.quantizeCacheWidth(240, devicePixelRatio: 3.0),
        780,
      );
      // 360 * 3.0 = 1080 -> 1080 档
      expect(
        FilmlyImageCache.quantizeCacheWidth(360, devicePixelRatio: 3.0),
        1080,
      );
    });

    test('超出最大分档时钳制到最大档位', () {
      expect(
        FilmlyImageCache.quantizeCacheWidth(1200, devicePixelRatio: 3.0),
        FilmlyImageCache.decodeWidthBuckets.last,
      );
    });

    test('微小布局差异落在同一分档以确保内存缓存复用', () {
      final shelfWidth = FilmlyImageCache.quantizeCacheWidth(
        114,
        devicePixelRatio: 3.0,
      );
      final gridWidth = FilmlyImageCache.quantizeCacheWidth(
        106,
        devicePixelRatio: 3.0,
      );
      expect(shelfWidth, gridWidth);
      expect(shelfWidth, 360);
    });
  });

  group('FilmlyImageCache URL 解析与列表/详情复用', () {
    test('同一 TMDB 相对路径在列表与详情生成完全一致的 w500 URL', () {
      const relativePath = '/abc123poster.jpg';
      final listUrl = FilmlyImageCache.posterNetworkUrl(relativePath);
      final defaultUrl = FilmlyImageCache.networkUrl(relativePath);
      expect(listUrl, 'https://image.tmdb.org/t/p/w500/abc123poster.jpg');
      expect(listUrl, defaultUrl);
    });

    test('完整 http/https URL 原样保留且自动去除首尾空白', () {
      const raw = '  https://example.com/posters/movie.jpg  ';
      expect(
        FilmlyImageCache.posterNetworkUrl(raw),
        'https://example.com/posters/movie.jpg',
      );
    });

    test('本地文件路径或空路径返回 null', () {
      expect(FilmlyImageCache.posterNetworkUrl(''), isNull);
      expect(FilmlyImageCache.posterNetworkUrl('   '), isNull);
      expect(FilmlyImageCache.posterNetworkUrl(null), isNull);
      expect(
        FilmlyImageCache.posterNetworkUrl('C:\\movies\\poster.jpg'),
        isNull,
      );
    });

    test('相同 URL 与相同分档 memCacheWidth 构造的 ImageProvider 相等并命中同一缓存 key', () {
      const url = 'https://image.tmdb.org/t/p/w500/shared_poster.jpg';
      final providerA = FilmlyImageCache.buildNetworkProvider(
        url,
        memCacheWidth: FilmlyImageCache.posterSharedCacheWidth,
      );
      final providerB = FilmlyImageCache.buildNetworkProvider(
        url,
        memCacheWidth: FilmlyImageCache.posterSharedCacheWidth,
      );
      expect(providerA, equals(providerB));
      expect(providerA.hashCode, equals(providerB.hashCode));
    });

    test('内存缓存未命中时开启淡入，已命中时跳过淡入 (Duration.zero)', () {
      final cache = ImageCache();
      const provider = ResizeImage(
        NetworkImage('https://image.tmdb.org/t/p/w500/hit_test.jpg'),
        width: FilmlyImageCache.posterSharedCacheWidth,
      );

      expect(
        FilmlyImageCache.isProviderInMemoryCache(provider, cache: cache),
        isFalse,
      );
      expect(
        FilmlyImageCache.resolveFadeInDuration(isMemoryCacheHit: false),
        const Duration(milliseconds: 120),
      );
      expect(
        FilmlyImageCache.resolveFadeInDuration(isMemoryCacheHit: true),
        Duration.zero,
      );
    });
  });

  group('FilmlyImageCache.posterHeroTag 生成与防冲突', () {
    test('未指定 scope 时生成标准 poster_<id> 标签', () {
      expect(
        FilmlyImageCache.posterHeroTag('movie-101'),
        'poster_movie-101',
      );
    });

    test('指定不同货架 scope 时生成带作用域前缀的不冲突标签', () {
      const mediaId = 'movie-inception';
      final favTag = FilmlyImageCache.posterHeroTag(
        mediaId,
        scope: 'home_fav',
      );
      final movieTag = FilmlyImageCache.posterHeroTag(
        mediaId,
        scope: 'home_movies',
      );
      final libraryTag = FilmlyImageCache.posterHeroTag(
        mediaId,
        scope: 'library',
      );

      expect(favTag, 'poster_home_fav_movie-inception');
      expect(movieTag, 'poster_home_movies_movie-inception');
      expect(libraryTag, 'poster_library_movie-inception');
      expect(favTag, isNot(equals(movieTag)));
      expect(movieTag, isNot(equals(libraryTag)));
    });

    test('空 mediaId 返回空字符串', () {
      expect(FilmlyImageCache.posterHeroTag(''), '');
      expect(FilmlyImageCache.posterHeroTag('   ', scope: 'home_fav'), '');
    });
  });
}
