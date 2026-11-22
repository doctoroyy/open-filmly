import 'dart:convert';

import '../../data/database/database.dart';
import '../../data/models/media.dart';
import 'tmdb_metadata_service.dart';

/// TMDB 演员（Credits）持久化缓存记录（保存在数据库 `config` 表中，带 TTL）。
class TmdbCachedCredits {
  const TmdbCachedCredits({required this.cast, required this.updatedAt});

  final List<TmdbCastMember> cast;
  final DateTime updatedAt;

  /// 判断缓存是否已超过 [ttl]（默认 30 天）。
  bool isExpired({DateTime? now, Duration ttl = const Duration(days: 30)}) {
    final clock = now ?? DateTime.now();
    return clock.difference(updatedAt) >= ttl;
  }

  Map<String, dynamic> toJson() => {
    'updatedAt': updatedAt.toIso8601String(),
    'cast': cast.map((member) => member.toJson()).toList(growable: false),
  };

  static TmdbCachedCredits? tryFromJsonString(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final updatedAtRaw = decoded['updatedAt']?.toString();
      final updatedAt = updatedAtRaw == null
          ? null
          : DateTime.tryParse(updatedAtRaw);
      if (updatedAt == null) return null;
      final castRaw = decoded['cast'];
      if (castRaw is! List) return null;
      final cast = castRaw
          .whereType<Map<String, dynamic>>()
          .map(TmdbCastMember.fromJson)
          .where((member) => member.name.isNotEmpty)
          .toList(growable: false);
      return TmdbCachedCredits(cast: cast, updatedAt: updatedAt);
    } catch (_) {
      return null;
    }
  }
}

/// 演员数据持久化缓存服务（按 `tmdbId + type` 聚合存储，默认 TTL 30 天）。
///
/// 支持：
/// - 缓存未过期时直接命中秒出；
/// - 缓存过期时先返回旧缓存供 UI 秒出，同时支持后台刷新写入新缓存；
/// - 无 API Key 时若本地已有缓存仍可离线展示；
/// - 请求失败时若无缓存则向上抛出异常，供详情页显示「演员信息加载失败 · 重试」。
class TmdbCreditsCacheService {
  TmdbCreditsCacheService(
    this._db,
    this._tmdbService, {
    this.ttl = const Duration(days: 30),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const _keyPrefix = 'tmdb_credits:';

  final AppDatabase _db;
  final TmdbMetadataService _tmdbService;
  final Duration ttl;
  final DateTime Function() _clock;

  /// 生成按类型与 TMDB ID 唯一标识的缓存键（如 `tmdb_credits:movie:242`）。
  static String cacheKeyFor({
    required Object tmdbId,
    required MediaType type,
  }) {
    final kind = type == MediaType.tv ? 'tv' : 'movie';
    return '$_keyPrefix$kind:$tmdbId';
  }

  /// 读取本地持久化缓存（无论是否过期均返回，由调用方根据 [TmdbCachedCredits.isExpired] 判断）。
  Future<TmdbCachedCredits?> readCache({
    required Object tmdbId,
    required MediaType type,
  }) async {
    final key = cacheKeyFor(tmdbId: tmdbId, type: type);
    final row = await (_db.select(
      _db.configEntries,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    if (row == null) return null;
    return TmdbCachedCredits.tryFromJsonString(row.value);
  }

  /// 将演员列表写入本地持久化缓存。
  Future<void> writeCache({
    required Object tmdbId,
    required MediaType type,
    required List<TmdbCastMember> cast,
    DateTime? updatedAt,
  }) async {
    final key = cacheKeyFor(tmdbId: tmdbId, type: type);
    final entry = TmdbCachedCredits(
      cast: cast,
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

  /// 从 TMDB 远端拉取最新演员表并更新本地缓存（仅当非空时写入缓存，避免瞬时异常覆盖有效数据）。
  ///
  /// 当网络错误或 HTTP 非 200 时抛出 [TmdbCreditsFetchException]。
  Future<List<TmdbCastMember>> fetchAndCache({
    required Object tmdbId,
    required MediaType type,
    required String apiKey,
    int limit = 12,
    String profileImageSize = 'w185',
  }) async {
    final fresh = await _tmdbService.fetchCredits(
      tmdbId: tmdbId,
      type: type,
      apiKey: apiKey,
      limit: limit,
      throwOnError: true,
      profileImageSize: profileImageSize,
    );
    if (fresh.isNotEmpty) {
      await writeCache(tmdbId: tmdbId, type: type, cast: fresh);
    }
    return fresh;
  }

  /// 判断给定缓存条目在当前时钟下是否已过期。
  bool isExpired(TmdbCachedCredits entry) {
    return entry.isExpired(now: _clock(), ttl: ttl);
  }
}
