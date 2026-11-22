import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:open_filmly/core/image/filmly_image_cache.dart';
import 'package:open_filmly/core/network/filmly_http_client.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/models/app_config.dart';
import 'package:open_filmly/data/models/episode.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/repositories/config_repository.dart';
import 'package:open_filmly/data/repositories/episode_repository.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/features/library/media_detail_page.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/services/metadata/tmdb_credits_cache_service.dart';
import 'package:open_filmly/services/metadata/tmdb_metadata_service.dart';
import 'package:open_filmly/services/metadata/tmdb_season_cache_service.dart';

void main() {
  tearDown(() {
    debugOverrideFilmlyHttpClientFactory = null;
    FilmlyImageCache.configureImageBaseUrl(null);
  });

  group('createFilmlyHttpClient 原生网络栈工厂测试', () {
    test('Apple 平台走原生客户端构造并透传超时参数', () {
      Duration? receivedTimeout;
      final fakeNative = MockClient((_) async => http.Response('ok', 200));
      final fakeFallback = MockClient((_) async => http.Response('fb', 200));

      final client = createFilmlyHttpClient(
        timeout: const Duration(seconds: 15),
        isApplePlatform: true,
        isTestEnvironment: false,
        appleClientBuilder: (timeout) {
          receivedTimeout = timeout;
          return fakeNative;
        },
        fallbackClientBuilder: () => fakeFallback,
      );

      expect(identical(client, fakeNative), isTrue);
      expect(receivedTimeout, const Duration(seconds: 15));
    });

    test('非 Apple 平台直接回退标准 http.Client', () {
      var appleCalled = false;
      final fakeFallback = MockClient((_) async => http.Response('fb', 200));

      final client = createFilmlyHttpClient(
        isApplePlatform: false,
        appleClientBuilder: (_) {
          appleCalled = true;
          return MockClient((_) async => http.Response('native', 200));
        },
        fallbackClientBuilder: () => fakeFallback,
      );

      expect(appleCalled, isFalse);
      expect(identical(client, fakeFallback), isTrue);
    });

    test('原生客户端初始化抛异常时平滑回退标准客户端', () {
      final fakeFallback = MockClient((_) async => http.Response('fb', 200));

      final client = createFilmlyHttpClient(
        isApplePlatform: true,
        isTestEnvironment: false,
        appleClientBuilder: (_) => throw UnsupportedError('native unavailable'),
        fallbackClientBuilder: () => fakeFallback,
      );

      expect(identical(client, fakeFallback), isTrue);
    });

    test('支持 debugOverrideFilmlyHttpClientFactory 注入覆盖', () {
      final injected = MockClient((_) async => http.Response('injected', 200));
      debugOverrideFilmlyHttpClientFactory = (_) => injected;

      final client = createFilmlyHttpClient();
      expect(identical(client, injected), isTrue);
    });
  });

  group('TMDB API / 图片镜像基址与本地路径防误判测试', () {
    test('AppConfig 序列化兼容自定义镜像字段与旧配置缺省值', () {
      final legacy = AppConfig.fromJson(const {'tmdbApiKey': 'abc'});
      expect(legacy.tmdbApiBaseUrl, '');
      expect(legacy.tmdbImageBaseUrl, '');

      const custom = AppConfig(
        tmdbApiKey: 'abc',
        tmdbApiBaseUrl: 'https://tmdb-api.example.com/3/',
        tmdbImageBaseUrl: 'https://tmdb-img.example.com/t/p/',
      );
      final restored = AppConfig.fromJson(custom.toJson());
      expect(restored.tmdbApiBaseUrl, 'https://tmdb-api.example.com/3/');
      expect(restored.tmdbImageBaseUrl, 'https://tmdb-img.example.com/t/p/');
    });

    test('TmdbMetadataService 归一化自定义基址并对非法值回退官方域名', () {
      expect(
        TmdbMetadataService.normalizeApiBaseUri(
          'https://proxy.example.com/3///',
        ).toString(),
        'https://proxy.example.com/3',
      );
      expect(
        TmdbMetadataService.normalizeApiBaseUri('not-a-url').toString(),
        TmdbMetadataService.defaultApiBaseUrl,
      );
      expect(
        TmdbMetadataService.normalizeImageBaseUrl(
          'https://img.example.com/t/p/',
        ),
        'https://img.example.com/t/p',
      );
      expect(
        TmdbMetadataService.normalizeImageBaseUrl(''),
        TmdbMetadataService.defaultImageBaseUrl,
      );
    });

    test('FilmlyImageCache 镜像重写与本地绝对路径过滤', () {
      // 本地绝对路径绝不误拼为 TMDB 网络地址
      expect(
        FilmlyImageCache.networkUrl('/Users/xiaoyu/Movies/poster.jpg'),
        isNull,
      );
      expect(
        FilmlyImageCache.networkUrl('/var/mobile/Containers/poster.jpg'),
        isNull,
      );

      // 配置自定义图片镜像后，相对路径与历史 TMDB 官方完整 URL 均自动重写
      FilmlyImageCache.configureImageBaseUrl('https://img-mirror.example.com/t/p/');
      expect(
        FilmlyImageCache.networkUrl('/abc.jpg', size: TmdbImageSize.w780),
        'https://img-mirror.example.com/t/p/w780/abc.jpg',
      );
      expect(
        FilmlyImageCache.posterNetworkUrl(
          'https://image.tmdb.org/t/p/w500/legacy.jpg',
        ),
        'https://img-mirror.example.com/t/p/w500/legacy.jpg',
      );
      // 非 TMDB 域名保持原样
      expect(
        FilmlyImageCache.posterNetworkUrl('https://cdn.other.com/poster.jpg'),
        'https://cdn.other.com/poster.jpg',
      );

      // 清空后恢复官方域名
      FilmlyImageCache.configureImageBaseUrl('');
      expect(
        FilmlyImageCache.posterNetworkUrl('/abc.jpg'),
        'https://image.tmdb.org/t/p/w500/abc.jpg',
      );
    });

    test('tmdbMetadataProvider 随 configProvider 应用自定义镜像基址', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final configRepo = ConfigRepository(db);
      await configRepo.save(
        const AppConfig(
          tmdbApiKey: 'k1',
          tmdbApiBaseUrl: 'https://api-mirror.example.com/3',
          tmdbImageBaseUrl: 'https://img-mirror.example.com/t/p',
        ),
      );

      final requestedUris = <Uri>[];
      final mockClient = MockClient((request) async {
        requestedUris.add(request.url);
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'episodes': [
                {
                  'episode_number': 1,
                  'name': '第一集',
                  'overview': '简介',
                  'still_path': '/ep1.jpg',
                  'air_date': '2025-01-01',
                  'vote_average': 8.5,
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          tmdbHttpClientProvider.overrideWithValue(mockClient),
        ],
      );
      addTearDown(container.dispose);

      // 先等待 configProvider 加载完成
      await container.read(configProvider.future);
      final tmdb = container.read(tmdbMetadataProvider);
      final eps = await tmdb.fetchSeasonEpisodes(
        tvId: 66732,
        seasonNumber: 1,
        apiKey: 'k1',
      );

      expect(requestedUris, hasLength(1));
      expect(requestedUris.first.host, 'api-mirror.example.com');
      expect(requestedUris.first.path, '/3/tv/66732/season/1');
      expect(
        eps[1]?.stillUrl,
        'https://img-mirror.example.com/t/p/w500/ep1.jpg',
      );
    });
  });

  group('TmdbSeasonCacheService 与按季批量缓存测试', () {
    late AppDatabase db;
    late MediaRepository mediaRepo;
    late ConfigRepository configRepo;
    late DateTime now;
    late int requestCount;
    late Future<http.Response> Function(http.Request request) handler;
    late TmdbMetadataService tmdbService;
    late TmdbSeasonCacheService seasonCacheService;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      mediaRepo = MediaRepository(db);
      configRepo = ConfigRepository(db);
      now = DateTime.utc(2026, 11, 22, 12, 0);
      requestCount = 0;
      handler = (_) async => http.Response('', 404);
      final client = MockClient((request) async {
        requestCount++;
        return handler(request);
      });
      tmdbService = TmdbMetadataService(client);
      seasonCacheService = TmdbSeasonCacheService(
        db,
        tmdbService,
        ttl: const Duration(days: 30),
        clock: () => now,
      );

      await mediaRepo.upsert(
        Media(
          id: 'tv-66732',
          title: '怪奇物语',
          year: '2016',
          type: MediaType.tv,
          path: '/tv/stranger-things',
          posterPath: 'https://image.tmdb.org/t/p/w500/show_poster.jpg',
          detailsJson: jsonEncode({
            'tmdbId': 66732,
            'backdrop_path': '/show_backdrop.jpg',
          }),
        ),
      );
      await configRepo.save(const AppConfig(tmdbApiKey: 'valid-key'));
    });

    tearDown(() async {
      await db.close();
    });

    ProviderContainer createContainer() {
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          databaseProvider.overrideWithValue(db),
          tmdbMetadataProvider.overrideWithValue(tmdbService),
          tmdbSeasonCacheProvider.overrideWithValue(seasonCacheService),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('同季多集读取合并为单次整季请求并持久化，再次读取 0 请求命中缓存', () async {
      handler = (request) async {
        if (request.url.path == '/3/tv/66732/season/1') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'episodes': [
                  {
                    'episode_number': 1,
                    'name': '第一集：威尔失踪',
                    'overview': '霍金斯小镇',
                    'still_path': '/s1e1.jpg',
                    'air_date': '2016-07-15',
                    'vote_average': 8.2,
                  },
                  {
                    'episode_number': 2,
                    'name': '第二集：枫树街的怪人',
                    'overview': '寻找线索',
                    'still_path': '/s1e2.jpg',
                    'air_date': '2016-07-15',
                    'vote_average': 8.4,
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('', 404);
      };

      final container1 = createContainer();
      final results = await Future.wait([
        container1.read(
          episodeDetailsProvider((
            showId: 'tv-66732',
            season: 1,
            episode: 1,
          )).future,
        ),
        container1.read(
          episodeDetailsProvider((
            showId: 'tv-66732',
            season: 1,
            episode: 2,
          )).future,
        ),
      ]);

      expect(requestCount, 1);
      expect(results[0]?.name, '第一集：威尔失踪');
      expect(
        results[0]?.stillUrl,
        'https://image.tmdb.org/t/p/w500/s1e1.jpg',
      );
      expect(results[1]?.name, '第二集：枫树街的怪人');

      // 新容器再次读取应直接命中 SQLite 持久化缓存，不触发网络请求
      final container2 = createContainer();
      final cachedEp2 = await container2.read(
        episodeDetailsProvider((
          showId: 'tv-66732',
          season: 1,
          episode: 2,
        )).future,
      );
      expect(requestCount, 1);
      expect(cachedEp2?.name, '第二集：枫树街的怪人');
    });

    test('超过 30 天 TTL 时先秒出旧缓存并后台静默刷新', () async {
      await seasonCacheService.writeCache(
        tmdbId: 66732,
        seasonNumber: 1,
        episodes: const {
          1: TmdbEpisodeDetails(
            name: '旧标题',
            overview: '旧简介',
            stillUrl: 'https://image.tmdb.org/t/p/w500/old.jpg',
            airDate: '2016-07-15',
            rating: '8.0',
          ),
        },
        updatedAt: now.subtract(const Duration(days: 31)),
      );

      handler = (request) async {
        if (request.url.path == '/3/tv/66732/season/1') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'episodes': [
                  {
                    'episode_number': 1,
                    'name': '新标题',
                    'overview': '新简介',
                    'still_path': '/fresh.jpg',
                    'air_date': '2016-07-15',
                    'vote_average': 8.9,
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('', 404);
      };

      final container = createContainer();
      final updates = <Map<int, TmdbEpisodeDetails>>[];
      container.listen<AsyncValue<Map<int, TmdbEpisodeDetails>>>(
        seasonEpisodesProvider((showId: 'tv-66732', season: 1)),
        (_, next) {
          final value = next.asData?.value;
          if (value != null) updates.add(value);
        },
        fireImmediately: true,
      );

      final initial = await container.read(
        seasonEpisodesProvider((showId: 'tv-66732', season: 1)).future,
      );
      expect(initial[1]?.name, '旧标题');

      for (var i = 0; i < 20 && updates.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(requestCount, 1);
      final refreshed = await container.read(
        seasonEpisodesProvider((showId: 'tv-66732', season: 1)).future,
      );
      expect(refreshed[1]?.name, '新标题');
      expect(
        refreshed[1]?.stillUrl,
        'https://image.tmdb.org/t/p/w500/fresh.jpg',
      );
    });

    test('单季网络异常时降级返回空 Map 不抛出异常', () async {
      handler = (_) async => throw TimeoutException('timeout');
      final container = createContainer();
      final result = await container.read(
        seasonEpisodesProvider((showId: 'tv-66732', season: 1)).future,
      );
      expect(result, isEmpty);
    });

    test('seasonEpisodesProvider 网络失败返回空 Map 时不永久 keepAlive，恢复网络重新订阅可拉取', () async {
      var failFirst = true;
      handler = (request) async {
        if (failFirst) {
          return http.Response('error', 503);
        }
        if (request.url.path == '/3/tv/66732/season/1') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'episodes': [
                  {
                    'episode_number': 1,
                    'name': '恢复后的第一集',
                    'overview': '',
                    'still_path': '/recovered_s1e1.jpg',
                    'air_date': '2016-07-15',
                    'vote_average': 8.6,
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('', 404);
      };

      final container = createContainer();
      const seasonKey = (showId: 'tv-66732', season: 1);

      final sub1 = container.listen(seasonEpisodesProvider(seasonKey), (_, _) {});
      final first = await container.read(seasonEpisodesProvider(seasonKey).future);
      expect(first, isEmpty);

      // 释放所有监听后，未 keepAlive 的失败态应自动销毁；恢复网络后再次订阅必须重新请求成功
      sub1.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      failFirst = false;

      final sub2 = container.listen(seasonEpisodesProvider(seasonKey), (_, _) {});
      addTearDown(sub2.close);
      final recovered = await container.read(
        seasonEpisodesProvider(seasonKey).future,
      );
      expect(recovered[1]?.name, '恢复后的第一集');
      expect(
        recovered[1]?.stillUrl,
        'https://image.tmdb.org/t/p/w500/recovered_s1e1.jpg',
      );
    });

    test('episodeDetailsProvider 在整季返回空或缺集时回退单集 fetchEpisodeDetails', () async {
      handler = (request) async {
        if (request.url.path == '/3/tv/66732/season/1') {
          return http.Response(jsonEncode({'episodes': []}), 200);
        }
        if (request.url.path == '/3/tv/66732/season/1/episode/1') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'episode_number': 1,
                'name': '单集回退标题',
                'overview': '单集简介',
                'still_path': '/single_ep1.jpg',
                'air_date': '2016-07-15',
                'vote_average': 8.7,
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('', 404);
      };

      final container = createContainer();
      final detail = await container.read(
        episodeDetailsProvider((
          showId: 'tv-66732',
          season: 1,
          episode: 1,
        )).future,
      );

      expect(detail?.name, '单集回退标题');
      expect(
        detail?.stillUrl,
        'https://image.tmdb.org/t/p/w500/single_ep1.jpg',
      );
    });
  });

  group('分集剧照多级回退链与演员错误诊断 Widget 测试', () {
    test('resolveEpisodeStillCandidates 按 剧照 → 剧集横幅 → 剧集海报 排序并去重', () {
      final show = Media(
        id: 'tv-1',
        title: '测试剧集',
        year: '2024',
        type: MediaType.tv,
        path: '/tv/test',
        posterPath: '/poster.jpg',
        detailsJson: jsonEncode({'backdrop_path': '/backdrop.jpg'}),
      );

      expect(
        resolveEpisodeStillCandidates(stillUrl: '/still.jpg', show: show),
        [
          'https://image.tmdb.org/t/p/w500/still.jpg',
          'https://image.tmdb.org/t/p/w780/backdrop.jpg',
          'https://image.tmdb.org/t/p/w500/poster.jpg',
        ],
      );

      // 无单集剧照时自动回退到剧集横幅与海报
      expect(resolveEpisodeStillCandidates(stillUrl: null, show: show), [
        'https://image.tmdb.org/t/p/w780/backdrop.jpg',
        'https://image.tmdb.org/t/p/w500/poster.jpg',
      ]);
    });

    test('TmdbCreditsCacheService.fetchAndCache 返回空列表时不覆盖有效缓存', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final client = MockClient(
        (_) async => http.Response(jsonEncode({'cast': []}), 200),
      );
      final service = TmdbCreditsCacheService(db, TmdbMetadataService(client));

      await service.writeCache(
        tmdbId: 99,
        type: MediaType.movie,
        cast: const [
          TmdbCastMember(
            name: '保留演员',
            character: '主角',
            profileUrl: null,
          ),
        ],
      );

      final fresh = await service.fetchAndCache(
        tmdbId: 99,
        type: MediaType.movie,
        apiKey: 'demo',
      );
      expect(fresh, isEmpty);

      final stored = await service.readCache(tmdbId: 99, type: MediaType.movie);
      expect(stored?.cast.map((e) => e.name), ['保留演员']);
    });

    testWidgets('剧集单集无剧照时优雅回退剧集封面且保留 E01 徽标；演员区分超时/无效 Key/未配置 Key', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final mediaRepo = MediaRepository(db);
      final episodeRepo = EpisodeRepository(db);
      final configRepo = ConfigRepository(db);

      await mediaRepo.upsert(
        Media(
          id: 'tv-show-1',
          title: '怪奇物语',
          year: '2016',
          type: MediaType.tv,
          path: '/tv/st',
          posterPath: 'https://image.tmdb.org/t/p/w500/st_poster.jpg',
          detailsJson: jsonEncode({
            'tmdbId': 66732,
            'backdrop_path': '/st_backdrop.jpg',
          }),
        ),
      );
      await episodeRepo.upsert(
        const Episode(
          id: 'tv-show-1_s1e1',
          showId: 'tv-show-1',
          seasonNumber: 1,
          episodeNumber: 1,
          title: '第一集',
          path: '/tv/st/S01E01.mkv',
        ),
      );

      // 场景 1：未配置 TMDB Key，分集无剧照应回退到剧集 backdrop，演员区提示配置 Key
      await configRepo.save(const AppConfig(tmdbApiKey: ''));

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          retry: (_, _) => null,
          overrides: [databaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: const MediaDetailPage(id: 'tv-show-1'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 确认分集卡片使用了剧集 backdrop 作为回退图并保留 E01 徽标
      final episodeCardFinder = find.byKey(
        const Key('episode_card_tv-show-1_s1e1'),
      );
      expect(episodeCardFinder, findsOneWidget);
      final fallbackImage = tester.widget<FilmlyNetworkImage>(
        find
            .descendant(
              of: episodeCardFinder,
              matching: find.byType(FilmlyNetworkImage),
            )
            .first,
      );
      expect(
        fallbackImage.imageUrl,
        'https://image.tmdb.org/t/p/w780/st_backdrop.jpg',
      );
      expect(
        find.descendant(of: episodeCardFinder, matching: find.text('E01')),
        findsWidgets,
      );
      expect(find.text('配置 TMDB Key 查看演员 · 去设置'), findsOneWidget);

      // 场景 2：TMDB Key 返回 401 时提示「TMDB Key 无效 · 去设置」
      await configRepo.save(const AppConfig(tmdbApiKey: 'bad-key'));
      final client401 = MockClient((_) async => http.Response('Unauthorized', 401));
      final tmdb401 = TmdbMetadataService(client401);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          retry: (_, _) => null,
          overrides: [
            databaseProvider.overrideWithValue(db),
            tmdbMetadataProvider.overrideWithValue(tmdb401),
            tmdbCreditsCacheProvider.overrideWithValue(
              TmdbCreditsCacheService(db, tmdb401),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: const MediaDetailPage(id: 'tv-show-1'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('TMDB Key 无效 · 去设置'), findsOneWidget);

      // 场景 3：请求超时时提示「连接 TMDB 超时 · 重试」
      final clientTimeout = MockClient(
        (_) async => throw TimeoutException('connect timeout'),
      );
      final tmdbTimeout = TmdbMetadataService(clientTimeout);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          retry: (_, _) => null,
          overrides: [
            databaseProvider.overrideWithValue(db),
            tmdbMetadataProvider.overrideWithValue(tmdbTimeout),
            tmdbCreditsCacheProvider.overrideWithValue(
              TmdbCreditsCacheService(db, tmdbTimeout),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: const MediaDetailPage(id: 'tv-show-1'),
          ),
        ),
      );
      // _get 在超时时会重试 3 次（含 250ms + 500ms 退避延迟），推进测试时钟等待所有重试与定时器完成
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(find.text('连接 TMDB 超时 · 重试'), findsOneWidget);

      // 清空剩余重试定时器，确保无 pending timer 泄漏
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('_EpisodeCard 加载中不提前渲染剧集 backdrop，加载完成后渲染各集独立剧照', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(520, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final mediaRepo = MediaRepository(db);
      final episodeRepo = EpisodeRepository(db);
      final configRepo = ConfigRepository(db);

      await mediaRepo.upsert(
        Media(
          id: 'tv-show-2',
          title: '怪奇物语',
          year: '2016',
          type: MediaType.tv,
          path: '/tv/st2',
          posterPath: 'https://image.tmdb.org/t/p/w500/st2_poster.jpg',
          detailsJson: jsonEncode({
            'tmdbId': 66732,
            'backdrop_path': '/st2_backdrop.jpg',
          }),
        ),
      );
      await episodeRepo.upsert(
        const Episode(
          id: 'tv-show-2_s1e1',
          showId: 'tv-show-2',
          seasonNumber: 1,
          episodeNumber: 1,
          title: '第1集',
          path: '/tv/st2/S01E01.mkv',
        ),
      );
      await episodeRepo.upsert(
        const Episode(
          id: 'tv-show-2_s1e2',
          showId: 'tv-show-2',
          seasonNumber: 1,
          episodeNumber: 2,
          title: '第2集',
          path: '/tv/st2/S01E02.mkv',
        ),
      );
      await configRepo.save(const AppConfig(tmdbApiKey: 'valid-key'));

      final seasonCompleter = Completer<http.Response>();
      final client = MockClient((request) async {
        if (request.url.path == '/3/tv/66732/season/1') {
          return seasonCompleter.future;
        }
        return http.Response(jsonEncode({'cast': []}), 200);
      });
      final tmdb = TmdbMetadataService(client);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          retry: (_, _) => null,
          overrides: [
            databaseProvider.overrideWithValue(db),
            tmdbMetadataProvider.overrideWithValue(tmdb),
            tmdbSeasonCacheProvider.overrideWithValue(
              TmdbSeasonCacheService(db, tmdb),
            ),
            tmdbCreditsCacheProvider.overrideWithValue(
              TmdbCreditsCacheService(db, tmdb),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: const MediaDetailPage(id: 'tv-show-2'),
          ),
        ),
      );

      // 让 FutureProvider 进入 loading 状态
      await tester.pump();
      await tester.pump();

      final card1Finder = find.byKey(const Key('episode_card_tv-show-2_s1e1'));
      final card2Finder = find.byKey(const Key('episode_card_tv-show-2_s1e2'));
      expect(card1Finder, findsOneWidget);
      expect(card2Finder, findsOneWidget);

      // 加载过程中只显示占位 E01 / E02，不提前使用剧集 backdrop 填充每集封面
      expect(
        find.descendant(
          of: card1Finder,
          matching: find.byType(FilmlyNetworkImage),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: card2Finder,
          matching: find.byType(FilmlyNetworkImage),
        ),
        findsNothing,
      );

      // 完成整季返回后，每集独立展示自己的 stillUrl 且带有唯一 ValueKey
      seasonCompleter.complete(
        http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'episodes': [
                {
                  'episode_number': 1,
                  'name': '向导',
                  'overview': '',
                  'still_path': '/ep1_still.jpg',
                  'air_date': '2016-07-15',
                  'vote_average': 8.2,
                },
                {
                  'episode_number': 2,
                  'name': '怪人',
                  'overview': '',
                  'still_path': '/ep2_still.jpg',
                  'air_date': '2016-07-15',
                  'vote_average': 8.4,
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await tester.pumpAndSettle();

      final img1 = tester.widget<FilmlyNetworkImage>(
        find.descendant(
          of: card1Finder,
          matching: find.byType(FilmlyNetworkImage),
        ),
      );
      final img2 = tester.widget<FilmlyNetworkImage>(
        find.descendant(
          of: card2Finder,
          matching: find.byType(FilmlyNetworkImage),
        ),
      );
      expect(img1.imageUrl, 'https://image.tmdb.org/t/p/w500/ep1_still.jpg');
      expect(
        img1.key,
        const ValueKey('0_https://image.tmdb.org/t/p/w500/ep1_still.jpg'),
      );
      expect(img2.imageUrl, 'https://image.tmdb.org/t/p/w500/ep2_still.jpg');
      expect(
        img2.key,
        const ValueKey('0_https://image.tmdb.org/t/p/w500/ep2_still.jpg'),
      );
    });
  });
}
