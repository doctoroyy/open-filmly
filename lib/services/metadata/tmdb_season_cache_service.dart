import 'dart:convert';

import '../../data/database/database.dart';
import 'tmdb_metadata_service.dart';

/// TMDB 整季分集元数据持久化缓存记录（保存在数据库 `config` 表中，带 TTL）。
class TmdbCachedSeason {
  const TmdbCachedSeason({required this.episodes, required this.updatedAt});

  final Map<int, TmdbEpisodeDetails> episodes;
  final DateTime updatedAt;

  /// 判断缓存是否已超过 [ttl]（默认 30 天）。
  bool isExpired({DateTime? now, Duration ttl = const Duration(days: 30)}) {
    final clock = now ?? DateTime.now();
    return clock.difference(updatedAt) >= ttl;
  }

  Map<String, dynamic> toJson() => {
    'updatedAt': updatedAt.toIso8601String(),
    'episodes': {
      for (final entry in episodes.entries)
        entry.key.toString(): entry.value.toJson(),
    },
  };

  static TmdbCachedSeason? tryFromJsonString(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final updatedAtRaw = decoded['updatedAt']?.toString();
      final updatedAt = updatedAtRaw == null
          ? null
          : DateTime.tryParse(updatedAtRaw);
      if (updatedAt == null) return null;

      final episodesRaw = decoded['episodes'];
      if (episodesRaw is! Map) return null;

      final episodes = <int, TmdbEpisodeDetails>{};
      for (final entry in episodesRaw.entries) {
        final episodeNum = int.tryParse(entry.key.toString());
        if (episodeNum == null) continue;
        if (entry.value is! Map) continue;
        episodes[episodeNum] = TmdbEpisodeDetails.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
      }
      return TmdbCachedSeason(episodes: episodes, updatedAt: updatedAt);
    } catch (_) {
      return null;
    }
  }
}

/// 剧集整季分集元数据持久化缓存服务（按 `tmdbId + seasonNumber` 聚合存储，默认 TTL 30 天）。
///
/// 通过单次 `fetchSeasonEpisodes` 批量拉取整季分集信息并持久化到 SQLite，
/// 彻底消除详情页按集逐个并发请求导致的 iOS 超时与剧照空白问题。
class TmdbSeasonCacheService {
  TmdbSeasonCacheService(
    this._db,
    this._tmdbService, {
    this.ttl = const Duration(days: 30),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const _keyPrefix = 'tmdb_season:';

  final AppDatabase _db;
  final TmdbMetadataService _tmdbService;
  final Duration ttl;
  final DateTime Function() _clock;

  /// 生成按 TMDB 剧集 ID 与季号唯一标识的缓存键（如 `tmdb_season:66732:1`）。
  static String cacheKeyFor({
    required Object tmdbId,
    required int seasonNumber,
  }) {
    return '$_keyPrefix$tmdbId:$seasonNumber';
  }

  /// 读取本地持久化缓存（无论是否过期均返回，由调用方根据 [isExpired] 决定是否后台刷新）。
  Future<TmdbCachedSeason?> readCache({
    required Object tmdbId,
    required int seasonNumber,
  }) async {
    final key = cacheKeyFor(tmdbId: tmdbId, seasonNumber: seasonNumber);
    final row = await (_db.select(
      _db.configEntries,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    if (row == null) return null;
    return TmdbCachedSeason.tryFromJsonString(row.value);
  }

  /// 将整季分集元数据写入本地持久化缓存。
  Future<void> writeCache({
    required Object tmdbId,
    required int seasonNumber,
    required Map<int, TmdbEpisodeDetails> episodes,
    DateTime? updatedAt,
  }) async {
    final key = cacheKeyFor(tmdbId: tmdbId, seasonNumber: seasonNumber);
    final entry = TmdbCachedSeason(
      episodes: episodes,
      updatedAt: updatedAt ?? _clock(),
    );
    await _db
        .into(_db.configEntries)
        .insertOnConflictUpdate(
          ConfigEntriesCompanion.insert(
            key: key,
            value: jsonEncode(entry.toJson()),
          ),
        );
  }

  /// 从 TMDB 远端按季批量拉取最新分集数据并更新缓存（仅在结果非空时覆盖缓存）。
  Future<Map<int, TmdbEpisodeDetails>> fetchAndCache({
    required Object tmdbId,
    required int seasonNumber,
    required String apiKey,
  }) async {
    final fresh = await _tmdbService.fetchSeasonEpisodes(
      tvId: tmdbId,
      seasonNumber: seasonNumber,
      apiKey: apiKey,
    );
    if (fresh.isNotEmpty) {
      await writeCache(
        tmdbId: tmdbId,
        seasonNumber: seasonNumber,
        episodes: fresh,
      );
    }
    return fresh;
  }

  /// 判断给定缓存条目在当前时钟下是否已过期。
  bool isExpired(TmdbCachedSeason entry) {
    return entry.isExpired(now: _clock(), ttl: ttl);
  }
}
