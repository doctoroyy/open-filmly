import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/models/app_config.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/models/playback_progress.dart';
import 'package:open_filmly/data/repositories/config_repository.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/data/repositories/playback_progress_repository.dart';
import 'package:open_filmly/features/library/media_detail_page.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/services/metadata/tmdb_credits_cache_service.dart';
import 'package:open_filmly/services/metadata/tmdb_metadata_service.dart';

void main() {
  late http.Client client;
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late ConfigRepository configRepo;
  late PlaybackProgressRepository progressRepo;
  late TmdbMetadataService tmdbService;
  late DateTime currentTime;
  late TmdbCreditsCacheService cacheService;
  late Future<http.Response> Function(http.Request request) handler;
  late int requestCount;

  setUp(() async {
    handler = (request) async => http.Response('', 404);
    requestCount = 0;
    client = MockClient((request) async {
      requestCount++;
      return handler(request);
    });
    db = AppDatabase(NativeDatabase.memory());
    mediaRepo = MediaRepository(db);
    configRepo = ConfigRepository(db);
    progressRepo = PlaybackProgressRepository(db);
    tmdbService = TmdbMetadataService(
      client,
      baseUri: Uri.parse('https://api.themoviedb.org/3'),
      imageBaseUrl: 'https://image.tmdb.org/t/p',
    );
    currentTime = DateTime.utc(2026, 11, 22, 12, 0);
    cacheService = TmdbCreditsCacheService(
      db,
      tmdbService,
      ttl: const Duration(days: 30),
      clock: () => currentTime,
    );
  });

  tearDown(() async {
    client.close();
    await db.close();
  });

  Future<void> seedMedia({
    String id = 'movie-242',
    int? tmdbId = 242,
    MediaType type = MediaType.movie,
    String title = '教父3',
    List<String> genres = const ['Crime', 'Sci-Fi & Fantasy'],
    String? overview = '第二代教父麦克·柯里昂寻求家族救赎。',
  }) async {
    await mediaRepo.upsert(
      Media(
        id: id,
        title: title,
        year: '1990',
        type: type,
        path: '/movies/godfather3.mkv',
        rating: '7.4',
        detailsJson: jsonEncode({
          'tmdbId': ?tmdbId,
          'overview': ?overview,
          'release_date': '1990-12-25',
          'genres': genres,
        }),
      ),
    );
  }

  ProviderContainer createContainer() {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        databaseProvider.overrideWithValue(db),
        tmdbMetadataProvider.overrideWithValue(tmdbService),
        tmdbCreditsCacheProvider.overrideWithValue(cacheService),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  group('castProvider 与 TmdbCreditsCacheService 缓存与容错测试', () {
    test('缓存命中：未过期时直接返回缓存且不发起网络请求', () async {
      await seedMedia();
      await configRepo.save(const AppConfig(tmdbApiKey: 'valid-key'));
      await cacheService.writeCache(
        tmdbId: 242,
        type: MediaType.movie,
        cast: const [
          TmdbCastMember(
            name: '阿尔·帕西诺',
            character: 'Michael Corleone',
            profileUrl: 'https://image.tmdb.org/t/p/w185/pacino.jpg',
          ),
        ],
        updatedAt: currentTime.subtract(const Duration(days: 5)),
      );

      final container = createContainer();
      final cast = await container.read(castProvider('movie-242').future);

      expect(cast, hasLength(1));
      expect(cast.first.name, '阿尔·帕西诺');
      expect(
        cast.first.profileUrl,
        'https://image.tmdb.org/t/p/w185/pacino.jpg',
      );
      expect(requestCount, 0);
    });

    test('无 TMDB API Key：无缓存时返回空列表且不发请求，有缓存时仍可读出缓存', () async {
      await seedMedia();
      await configRepo.save(const AppConfig(tmdbApiKey: ''));

      final container1 = createContainer();
      final emptyCast = await container1.read(castProvider('movie-242').future);
      expect(emptyCast, isEmpty);
      expect(requestCount, 0);

      // 写入本地缓存后，即便 API Key 为空也能离线展示
      await cacheService.writeCache(
        tmdbId: 242,
        type: MediaType.movie,
        cast: const [
          TmdbCastMember(
            name: '黛安·基顿',
            character: 'Kay Adams',
            profileUrl: null,
          ),
        ],
      );
      final container2 = createContainer();
      final cachedCast = await container2.read(
        castProvider('movie-242').future,
      );
      expect(cachedCast, hasLength(1));
      expect(cachedCast.first.name, '黛安·基顿');
      expect(requestCount, 0);
    });

    test('请求失败：无缓存且 TMDB 返回非 200 时抛出异常供 UI 显示重试占位', () async {
      await seedMedia();
      await configRepo.save(const AppConfig(tmdbApiKey: 'valid-key'));
      handler = (request) async => http.Response('Bad Gateway', 502);

      final container = createContainer();
      final completer = Completer<AsyncValue<List<TmdbCastMember>>>();
      container.listen<AsyncValue<List<TmdbCastMember>>>(
        castProvider('movie-242'),
        (_, next) {
          if (!next.isLoading && !completer.isCompleted) {
            completer.complete(next);
          }
        },
        fireImmediately: true,
      );

      final result = await completer.future;
      expect(result.hasError, isTrue);
      expect(result.error, isA<TmdbCreditsFetchException>());
      expect(requestCount, 1);
    });

    test('TTL 过期刷新：超过 30 天时先秒出旧缓存，并在后台静默拉取新数据更新缓存与状态', () async {
      await seedMedia();
      await configRepo.save(const AppConfig(tmdbApiKey: 'valid-key'));
      // 写入 31 天前的过期缓存
      await cacheService.writeCache(
        tmdbId: 242,
        type: MediaType.movie,
        cast: const [
          TmdbCastMember(
            name: '旧缓存演员',
            character: 'Old Role',
            profileUrl: null,
          ),
        ],
        updatedAt: currentTime.subtract(const Duration(days: 31)),
      );

      handler = (request) async {
        if (request.url.path == '/3/movie/242/credits') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'cast': [
                  {
                    'name': '安迪·加西亚',
                    'character': 'Vincent Mancini',
                    'profile_path': '/garcia.jpg',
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
      final updates = <List<TmdbCastMember>>[];
      container.listen<AsyncValue<List<TmdbCastMember>>>(
        castProvider('movie-242'),
        (_, next) {
          final value = next.asData?.value;
          if (value != null) updates.add(value);
        },
        fireImmediately: true,
      );

      final initial = await container.read(castProvider('movie-242').future);
      expect(initial.first.name, '旧缓存演员');

      // 等待后台刷新完成
      for (var i = 0; i < 20 && updates.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(requestCount, 1);
      final refreshed = await container.read(castProvider('movie-242').future);
      expect(refreshed.first.name, '安迪·加西亚');
      expect(
        refreshed.first.profileUrl,
        'https://image.tmdb.org/t/p/w185/garcia.jpg',
      );

      // 确认新数据已持久化且时间戳已更新为未过期
      final stored = await cacheService.readCache(
        tmdbId: 242,
        type: MediaType.movie,
      );
      expect(stored, isNotNull);
      expect(cacheService.isExpired(stored!), isFalse);
      expect(stored.cast.first.name, '安迪·加西亚');
    });
  });

  group('MediaDetailPage 演员重试占位与详情模块对齐 Widget 测试', () {
    testWidgets('网络请求失败且无缓存时显示「演员信息加载失败 · 重试」，点击重试可恢复显示', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await seedMedia(overview: null);
      await configRepo.save(const AppConfig(tmdbApiKey: 'valid-key'));
      await progressRepo.save(
        PlaybackProgress(
          mediaId: 'movie-242',
          position: const Duration(minutes: 20),
          duration: const Duration(minutes: 170),
          updatedAt: currentTime,
        ),
      );
      // 额外插入一部同类型推荐电影
      await seedMedia(
        id: 'movie-238',
        tmdbId: 238,
        title: '教父',
        genres: const ['Crime'],
      );

      var shouldSucceed = false;
      handler = (request) async {
        if (shouldSucceed && request.url.path == '/3/movie/242/credits') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'cast': [
                  {
                    'name': '阿尔·帕西诺',
                    'character': 'Michael Corleone',
                    'profile_path': null,
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Error', 500);
      };

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            tmdbMetadataProvider.overrideWithValue(tmdbService),
            tmdbCreditsCacheProvider.overrideWithValue(cacheService),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: const MediaDetailPage(id: 'movie-242'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 验证错误占位出现，且时长、中文化类型标签、相关推荐均正常渲染
      expect(find.text('演员信息加载失败 · 重试'), findsOneWidget);
      expect(find.text('170 分钟'), findsOneWidget);
      expect(find.text('犯罪'), findsOneWidget);
      expect(find.text('科幻奇幻'), findsOneWidget);
      expect(find.text('相关推荐'), findsOneWidget);
      expect(find.text('教父'), findsWidgets);

      // 切换服务端为成功并点击重试按钮
      shouldSucceed = true;
      await tester.tap(find.byKey(const Key('detail_cast_retry_button')));
      await tester.pumpAndSettle();

      expect(find.text('演员信息加载失败 · 重试'), findsNothing);
      expect(find.text('阿尔·帕西诺'), findsOneWidget);
    });
  });
}
