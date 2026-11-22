import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:http/http.dart' as http;

import '../core/image/filmly_image_cache.dart';
import '../core/network/filmly_http_client.dart';
import '../data/database/database.dart';
import '../data/models/app_config.dart';
import '../data/models/continue_watching_item.dart';
import '../data/models/episode.dart';
import '../data/models/library_shelf.dart';
import '../data/models/media.dart';
import '../data/models/media_library_query.dart';
import '../data/models/playback_progress.dart';
import '../data/repositories/config_repository.dart';
import '../data/repositories/episode_repository.dart';
import '../data/repositories/media_repository.dart';
import '../data/repositories/playback_progress_repository.dart';
import '../services/library/library_auto_scan_service.dart';
import '../services/library/library_metadata_sync_service.dart';
import '../services/library/library_scanner_service.dart';
import '../services/metadata/intelligent_name_recognizer.dart';
import '../services/metadata/tmdb_credits_cache_service.dart';
import '../services/metadata/tmdb_metadata_service.dart';
import '../services/metadata/tmdb_season_cache_service.dart';

/// App-lifetime drift database.
final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final mediaRepositoryProvider = Provider<MediaRepository>(
  (ref) => MediaRepository(ref.watch(databaseProvider)),
);

final configRepositoryProvider = Provider<ConfigRepository>(
  (ref) => ConfigRepository(ref.watch(databaseProvider)),
);

final playbackProgressRepositoryProvider = Provider<PlaybackProgressRepository>(
  (ref) => PlaybackProgressRepository(ref.watch(databaseProvider)),
);

final episodeRepositoryProvider = Provider<EpisodeRepository>(
  (ref) => EpisodeRepository(ref.watch(databaseProvider)),
);

final libraryScannerProvider = Provider<LibraryScannerService>(
  (ref) => LibraryScannerService(
    ref.watch(mediaRepositoryProvider),
    ref.watch(episodeRepositoryProvider),
  ),
);

final tmdbHttpClientProvider = Provider<http.Client>((ref) {
  final client = createFilmlyHttpClient();
  ref.onDispose(client.close);
  return client;
});

final tmdbMetadataProvider = Provider<TmdbMetadataService>((ref) {
  final config = ref.watch(configProvider).asData?.value;
  final apiBaseUri = TmdbMetadataService.normalizeApiBaseUri(
    config?.tmdbApiBaseUrl,
  );
  final imageBaseUrl = TmdbMetadataService.normalizeImageBaseUrl(
    config?.tmdbImageBaseUrl,
  );
  FilmlyImageCache.configureImageBaseUrl(config?.tmdbImageBaseUrl);
  return TmdbMetadataService(
    ref.watch(tmdbHttpClientProvider),
    baseUri: apiBaseUri,
    imageBaseUrl: imageBaseUrl,
  );
});

/// TMDB 演员（Credits）持久化缓存服务（默认 TTL 30 天）。
final tmdbCreditsCacheProvider = Provider<TmdbCreditsCacheService>((ref) {
  return TmdbCreditsCacheService(
    ref.watch(databaseProvider),
    ref.watch(tmdbMetadataProvider),
  );
});

/// TMDB 整季分集元数据持久化缓存服务（默认 TTL 30 天）。
final tmdbSeasonCacheProvider = Provider<TmdbSeasonCacheService>((ref) {
  return TmdbSeasonCacheService(
    ref.watch(databaseProvider),
    ref.watch(tmdbMetadataProvider),
  );
});

final intelligentNameRecognizerProvider = Provider<IntelligentNameRecognizer>((
  ref,
) {
  return IntelligentNameRecognizer(ref.watch(tmdbHttpClientProvider));
});

final libraryMetadataSyncProvider = Provider<LibraryMetadataSyncService>((ref) {
  return LibraryMetadataSyncService(
    ref.watch(mediaRepositoryProvider),
    ref.watch(tmdbMetadataProvider),
    ref.watch(intelligentNameRecognizerProvider),
    ref.watch(episodeRepositoryProvider),
  );
});

final libraryAutoScanProvider = Provider<LibraryAutoScanService>((ref) {
  return LibraryAutoScanService(
    ref.watch(libraryScannerProvider),
    ref.watch(libraryMetadataSyncProvider),
    ref.watch(mediaRepositoryProvider),
    ref.watch(episodeRepositoryProvider),
  );
});

/// Current application config, loaded from the database and saved on change.
final configProvider = AsyncNotifierProvider<ConfigNotifier, AppConfig>(
  ConfigNotifier.new,
);

class ConfigNotifier extends AsyncNotifier<AppConfig> {
  @override
  Future<AppConfig> build() async {
    final config = await ref.watch(configRepositoryProvider).load();
    FilmlyImageCache.configureImageBaseUrl(config.tmdbImageBaseUrl);
    return config;
  }

  Future<void> save(AppConfig config) async {
    FilmlyImageCache.configureImageBaseUrl(config.tmdbImageBaseUrl);
    state = AsyncData(config);
    await ref.read(configRepositoryProvider).save(config);
  }
}

/// Library items of a given type, sorted by title.
final mediaLibraryProvider = FutureProvider.family<List<Media>, MediaType>((
  ref,
  type,
) {
  return ref.watch(mediaRepositoryProvider).getByType(type);
});

/// Browse a library section with search + sorting applied.
final mediaBrowseProvider =
    FutureProvider.family<List<Media>, MediaLibraryQuery>((ref, query) {
      return ref
          .watch(mediaRepositoryProvider)
          .browse(
            type: query.type,
            shelf: query.shelf,
            searchTerm: query.searchTerm,
            sort: query.sort,
            genreTerms: query.genreTerms,
          );
    });

/// Item counts grouped by media type (DB type column — not exclusive shelves).
final libraryCountsProvider = FutureProvider<Map<MediaType, int>>((ref) {
  return ref.watch(mediaRepositoryProvider).countByType();
});

/// Item counts per exclusive [LibraryShelf] — matches sidebar / 电影墙 rules
/// (e.g. only TMDB-matched rows count as 电影/电视剧).
final libraryShelfCountsProvider = FutureProvider<Map<LibraryShelf, int>>((
  ref,
) {
  return ref.watch(mediaRepositoryProvider).countByShelf();
});

/// Recently added items for the dashboard surfaces.
final recentMediaProvider = FutureProvider<List<Media>>((ref) {
  return ref.watch(mediaRepositoryProvider).getRecentlyAdded();
});

/// Favorited items, for the favorites shelf/route.
final favoritesProvider = FutureProvider<List<Media>>((ref) {
  return ref.watch(mediaRepositoryProvider).getFavorites();
});

/// Top-rated items for featured shelves and sidebar highlights.
final topRatedMediaProvider = FutureProvider<List<Media>>((ref) {
  return ref
      .watch(mediaRepositoryProvider)
      .browse(sort: MediaSort.rating, limit: 8);
});

/// Featured movies for the home overview (exclusive [LibraryShelf.movie]).
final featuredMoviesProvider = FutureProvider<List<Media>>((ref) {
  return ref
      .watch(mediaRepositoryProvider)
      .browse(
        shelf: LibraryShelf.movie,
        sort: MediaSort.recentlyAdded,
        limit: 8,
      );
});

/// Featured TV shows for the home overview (exclusive [LibraryShelf.tv]).
final featuredTvProvider = FutureProvider<List<Media>>((ref) {
  return ref
      .watch(mediaRepositoryProvider)
      .browse(shelf: LibraryShelf.tv, sort: MediaSort.recentlyAdded, limit: 8);
});

/// Global dashboard search across the whole library.
final mediaSearchProvider = FutureProvider.family<List<Media>, String>((
  ref,
  query,
) {
  return ref.watch(mediaRepositoryProvider).search(query);
});

/// Single media item by id for the detail route.
final mediaByIdProvider = FutureProvider.family<Media?, String>((ref, id) {
  return ref.watch(mediaRepositoryProvider).getById(id);
});

/// Latest playback resume point for a single item.
final playbackProgressByMediaIdProvider =
    FutureProvider.family<PlaybackProgress?, String>((ref, id) {
      return ref.watch(playbackProgressRepositoryProvider).getByMediaId(id);
    });

/// Home dashboard shelf for items that should resume where the user left off.
final continueWatchingProvider = FutureProvider<List<ContinueWatchingItem>>((
  ref,
) async {
  final progressItems = await ref
      .watch(playbackProgressRepositoryProvider)
      .getContinueWatching();
  if (progressItems.isEmpty) return const [];

  final repo = ref.watch(mediaRepositoryProvider);
  final mediaItems = await Future.wait(
    progressItems.map((progress) => repo.getById(progress.mediaId)),
  );

  final entries = <ContinueWatchingItem>[];
  for (var i = 0; i < progressItems.length; i++) {
    final media = mediaItems[i];
    if (media == null) continue;
    entries.add(ContinueWatchingItem(media: media, progress: progressItems[i]));
  }
  return entries;
});

/// Media items that were recently watched or resumed.
final recentlyWatchedMediaProvider = FutureProvider<List<Media>>((ref) async {
  final items = await ref.watch(continueWatchingProvider.future);
  return items.map((item) => item.media).toList(growable: false);
});

/// Episodes for a TV show, grouped by season.
final episodesByShowProvider = FutureProvider.family<List<Season>, String>((
  ref,
  showId,
) {
  return ref.watch(episodeRepositoryProvider).getByShowGrouped(showId);
});

/// Episode count for a show (used in list views).
final episodeCountProvider = FutureProvider.family<int, String>((ref, showId) {
  return ref.watch(episodeRepositoryProvider).countByShow(showId);
});

/// Identifies one season of one show for batch season-episodes lookup.
typedef SeasonRef = ({String showId, int season});

/// Identifies one episode of one show for the episode-details lookup.
typedef EpisodeRef = ({String showId, int season, int episode});

/// 按季批量获取并持久化缓存分集元数据（`autoDispose` + 仅非空结果 `keepAlive` + 30 天 SQLite 缓存 + 过期后台刷新）。
///
/// 彻底替代逐集并发请求：每季仅发一次 `GET /tv/{id}/season/{s}`；
/// 仅当结果非空时调用 `ref.keepAlive()` 驻留内存；网络异常返回空 Map 时不保活，
/// 退出详情页即自动销毁，以便下次进入详情页自动重试，同时 UI 平滑回退展示剧集封面。
final seasonEpisodesProvider =
    FutureProvider.autoDispose.family<Map<int, TmdbEpisodeDetails>, SeasonRef>((
      ref,
      key,
    ) async {
      final show = await ref.watch(mediaByIdProvider(key.showId).future);
      final tmdbId = show?.tmdbId;
      if (tmdbId == null) return const {};

      final cacheService = ref.watch(tmdbSeasonCacheProvider);
      final cached = await cacheService.readCache(
        tmdbId: tmdbId,
        seasonNumber: key.season,
      );

      final config = await ref.watch(configProvider.future);
      final apiKey = config.tmdbApiKey.trim();

      if (cached != null && cached.episodes.isNotEmpty) {
        ref.keepAlive();
        if (cacheService.isExpired(cached) && apiKey.isNotEmpty) {
          unawaited(
            cacheService
                .fetchAndCache(
                  tmdbId: tmdbId,
                  seasonNumber: key.season,
                  apiKey: apiKey,
                )
                .then((fresh) {
                  if (fresh.isNotEmpty) {
                    ref.invalidateSelf();
                  }
                })
                .catchError((_) {
                  // 后台刷新失败时保留已展示的本地缓存。
                }),
          );
        }
        return cached.episodes;
      }

      if (apiKey.isEmpty) return const {};

      try {
        final fresh = await cacheService.fetchAndCache(
          tmdbId: tmdbId,
          seasonNumber: key.season,
          apiKey: apiKey,
        );
        if (fresh.isNotEmpty) {
          ref.keepAlive();
        }
        return fresh;
      } catch (_) {
        // 单季网络异常时降级返回空 Map（不保活），退出后自动销毁以便下次重进重试。
        return const {};
      }
    });

/// 单集 TMDB 元数据（`autoDispose` + 仅非空 `keepAlive`）：
/// 优先从整季批量缓存 [seasonEpisodesProvider] 读取对应集；
/// 若整季返回空或缺少该集，则回退请求单集元数据，避免局部缺集误展示剧集主图。
final episodeDetailsProvider =
    FutureProvider.autoDispose.family<TmdbEpisodeDetails?, EpisodeRef>((
      ref,
      key,
    ) async {
      final seasonEpisodes = await ref.watch(
        seasonEpisodesProvider((
          showId: key.showId,
          season: key.season,
        )).future,
      );
      final hit = seasonEpisodes[key.episode];
      if (hit != null) {
        ref.keepAlive();
        return hit;
      }

      final show = await ref.watch(mediaByIdProvider(key.showId).future);
      final tmdbId = show?.tmdbId;
      if (tmdbId == null) return null;

      final config = await ref.watch(configProvider.future);
      final apiKey = config.tmdbApiKey.trim();
      if (apiKey.isEmpty) return null;

      try {
        final single = await ref
            .watch(tmdbMetadataProvider)
            .fetchEpisodeDetails(
              tvId: tmdbId,
              seasonNumber: key.season,
              episodeNumber: key.episode,
              apiKey: apiKey,
            );
        if (single != null) {
          ref.keepAlive();
        }
        return single;
      } catch (_) {
        return null;
      }
    });

/// 详情页「相关演员」横向栏的演员列表（开启 keepAlive + 30 天持久化缓存）。
///
/// - 先读本地缓存秒出；若缓存已超过 TTL 则后台静默刷新并更新 state；
/// - 若无缓存且未配置 TMDB API Key，返回空列表；
/// - 若无缓存且网络请求失败，抛出 [TmdbCreditsFetchException] 以便 UI 显示重试占位。
final castProvider = FutureProvider.family<List<TmdbCastMember>, String>(
  retry: (_, _) => null,
  (ref, mediaId) async {
    ref.keepAlive();

  final media = await ref.watch(mediaByIdProvider(mediaId).future);
  final tmdbId = media?.tmdbId;
  if (media == null || tmdbId == null) return const [];

  final cacheService = ref.watch(tmdbCreditsCacheProvider);
  final cached = await cacheService.readCache(
    tmdbId: tmdbId,
    type: media.type,
  );

  final config = await ref.watch(configProvider.future);
  final apiKey = config.tmdbApiKey.trim();

  if (cached != null && cached.cast.isNotEmpty) {
    if (cacheService.isExpired(cached) && apiKey.isNotEmpty) {
      unawaited(
        cacheService
            .fetchAndCache(
              tmdbId: tmdbId,
              type: media.type,
              apiKey: apiKey,
            )
            .then((fresh) {
              if (fresh.isNotEmpty) {
                ref.invalidateSelf();
              }
            })
            .catchError((_) {
              // 后台刷新失败时保留已展示的本地缓存，不打断用户浏览。
            }),
      );
    }
    return cached.cast;
  }

  if (apiKey.isEmpty) return const [];

  return cacheService.fetchAndCache(
    tmdbId: tmdbId,
    type: media.type,
    apiKey: apiKey,
  );
});

/// 详情页「相关推荐」横向海报栏：基于当前影片类型与题材标签从本地媒体库智能推荐。
final relatedMediaProvider = FutureProvider.family<List<Media>, String>((
  ref,
  mediaId,
) async {
  final current = await ref.watch(mediaByIdProvider(mediaId).future);
  if (current == null) return const [];

  final candidates = await ref
      .watch(mediaRepositoryProvider)
      .browse(type: current.type, sort: MediaSort.rating);
  final currentTmdb = current.tmdbId?.toString();
  final currentGenres = current.genres
      .map((g) => g.trim().toLowerCase())
      .where((g) => g.isNotEmpty)
      .toSet();

  final scored = <({Media media, int overlap, double rating})>[];
  for (final item in candidates) {
    if (item.id == current.id) continue;
    if (currentTmdb != null &&
        currentTmdb.isNotEmpty &&
        item.tmdbId?.toString() == currentTmdb) {
      continue;
    }
    var overlap = 0;
    if (currentGenres.isNotEmpty) {
      for (final genre in item.genres) {
        if (currentGenres.contains(genre.trim().toLowerCase())) {
          overlap++;
        }
      }
    }
    final hasMetadata =
        item.tmdbId != null ||
        (item.posterPath != null && item.posterPath!.isNotEmpty);
    if (overlap == 0 && currentGenres.isNotEmpty && !hasMetadata) {
      continue;
    }
    final rating = double.tryParse(item.rating ?? '') ?? 0.0;
    scored.add((media: item, overlap: overlap, rating: rating));
  }

  scored.sort((a, b) {
    final byOverlap = b.overlap.compareTo(a.overlap);
    if (byOverlap != 0) return byOverlap;
    final aHasPoster =
        (a.media.posterPath != null && a.media.posterPath!.isNotEmpty) ? 1 : 0;
    final bHasPoster =
        (b.media.posterPath != null && b.media.posterPath!.isNotEmpty) ? 1 : 0;
    final byPoster = bHasPoster.compareTo(aHasPoster);
    if (byPoster != 0) return byPoster;
    return b.rating.compareTo(a.rating);
  });

  if (currentGenres.isNotEmpty && scored.any((e) => e.overlap > 0)) {
    return scored
        .where((e) => e.overlap > 0)
        .take(10)
        .map((e) => e.media)
        .toList(growable: false);
  }
  return scored.take(10).map((e) => e.media).toList(growable: false);
});

/// Invalidates every library-facing provider after a scan or metadata refresh,
/// so all dashboard shelves, library grids, and sidebar counts rebuild.
void invalidateLibraryViews(WidgetRef ref) {
  ref.invalidate(libraryCountsProvider);
  ref.invalidate(libraryShelfCountsProvider);
  ref.invalidate(recentMediaProvider);
  ref.invalidate(topRatedMediaProvider);
  ref.invalidate(featuredMoviesProvider);
  ref.invalidate(featuredTvProvider);
  ref.invalidate(continueWatchingProvider);
  ref.invalidate(recentlyWatchedMediaProvider);
  ref.invalidate(favoritesProvider);
  ref.invalidate(mediaLibraryProvider);
  ref.invalidate(mediaBrowseProvider);
  ref.invalidate(mediaSearchProvider);
  ref.invalidate(episodeCountProvider);
}
