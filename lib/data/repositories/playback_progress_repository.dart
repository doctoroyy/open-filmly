import 'dart:convert';

import 'package:drift/drift.dart';

import '../database/database.dart';
import '../models/playback_progress.dart';

/// Persists playback resume points in the shared config key-value store.
class PlaybackProgressRepository {
  PlaybackProgressRepository(this._db);

  static const _keyPrefix = 'playback_progress:';

  final AppDatabase _db;

  /// 按 `AppDatabase` 实例隔离的内存缓存：全量加载一次 `playback_progress:*`，避免电视剧详情页按集逐个查询 SQLite。
  static final Expando<_DbProgressCache> _dbCaches = Expando<_DbProgressCache>(
    'PlaybackProgressRepository._dbCaches',
  );

  _DbProgressCache get _cache => _dbCaches[_db] ??= _DbProgressCache();

  void invalidateCache() {
    _cache.clear();
  }

  Future<Map<String, PlaybackProgress>> _loadAllProgress() async {
    final cache = _cache;
    final cached = cache.allProgress;
    if (cached != null) return cached;
    final inFlight = cache.inFlight;
    if (inFlight != null) return inFlight;

    final future = () async {
      final rows = await (_db.select(
        _db.configEntries,
      )..where((t) => t.key.like('$_keyPrefix%'))).get();
      final map = <String, PlaybackProgress>{};
      for (final row in rows) {
        final mediaId = row.key.substring(_keyPrefix.length);
        final decoded = _decode(mediaId, row.value);
        if (decoded != null) {
          map[mediaId] = decoded;
        }
      }
      cache.allProgress = map;
      cache.inFlight = null;
      return map;
    }();
    cache.inFlight = future;
    return future;
  }

  Future<PlaybackProgress?> getByMediaId(String mediaId) async {
    final all = await _loadAllProgress();
    return all[mediaId];
  }

  Future<List<PlaybackProgress>> getContinueWatching({int limit = 12}) async {
    final all = await _loadAllProgress();

    final items =
        all.values
            .where((progress) => progress.shouldSurface)
            .toList(growable: false)
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

    return items.take(limit).toList(growable: false);
  }

  Future<void> save(PlaybackProgress progress) async {
    _cache.allProgress?[progress.mediaId] = progress;
    await _db
        .into(_db.configEntries)
        .insertOnConflictUpdate(
          ConfigEntriesCompanion.insert(
            key: _keyFor(progress.mediaId),
            value: jsonEncode(progress.toJson()),
          ),
        );
  }

  Future<void> clear(String mediaId) async {
    _cache.allProgress?.remove(mediaId);
    await (_db.delete(
      _db.configEntries,
    )..where((t) => t.key.equals(_keyFor(mediaId)))).go();
  }

  PlaybackProgress? _decode(String mediaId, String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return null;
      return PlaybackProgress.fromJson(mediaId, json);
    } catch (_) {
      return null;
    }
  }

  String _keyFor(String mediaId) => '$_keyPrefix$mediaId';
}

class _DbProgressCache {
  Map<String, PlaybackProgress>? allProgress;
  Future<Map<String, PlaybackProgress>>? inFlight;

  void clear() {
    allProgress = null;
    inFlight = null;
  }
}
