import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/intelligence/agent_conversation_repository.dart';
import 'package:open_filmly/data/intelligence/agent_models.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  test(
    'v4 to current keeps messages and adds results plus technical profiles',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'filmly-intelligence-migration-',
      );
      final file = File('${directory.path}/intelligence.sqlite');

      final legacy = sqlite.sqlite3.open(file.path);
      legacy.execute('''
      CREATE TABLE agent_conversation_messages (
        id TEXT NOT NULL PRIMARY KEY,
        conversation_id TEXT NOT NULL,
        sequence INTEGER NOT NULL,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        tools_json TEXT NULL,
        plan_id TEXT NULL,
        status TEXT NOT NULL DEFAULT 'complete',
        created_at TEXT NOT NULL
      )
    ''');
      legacy.execute('''
      INSERT INTO agent_conversation_messages (
        id,
        conversation_id,
        sequence,
        role,
        content,
        tools_json,
        plan_id,
        status,
        created_at
      ) VALUES (
        'legacy-message',
        'legacy-conversation',
        0,
        'model',
        '旧版会话仍然保留',
        '["get_library_stats"]',
        NULL,
        'complete',
        '2026-07-24T12:00:00.000'
      )
    ''');
      legacy.execute('PRAGMA user_version = 4');
      legacy.close();

      final database = IntelligenceDatabase(NativeDatabase(file));
      final repository = AgentConversationRepository(database);
      addTearDown(() async {
        await database.close();
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });

      final existing = await repository.listMessages('legacy-conversation');
      expect(existing, hasLength(1));
      expect(existing.single.content, '旧版会话仍然保留');
      expect(existing.single.toolsUsed, ['get_library_stats']);
      expect(existing.single.resultItems, isEmpty);

      final columns = await database
          .customSelect('PRAGMA table_info(agent_conversation_messages)')
          .get();
      expect(
        columns.map((row) => row.read<String>('name')),
        contains('results_json'),
      );
      final technicalTables = await database
          .customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE type = 'table' AND name = 'media_technical_profiles'",
          )
          .get();
      expect(technicalTables, hasLength(1));

      // The upgraded table can store the new payload without recreating or
      // replacing any existing row.
      await database.customStatement(
        'UPDATE agent_conversation_messages SET results_json = ? WHERE id = ?',
        [
          '[{"action":"openMedia","mediaId":"media-1","title":"唐朝诡事录"}]',
          'legacy-message',
        ],
      );
      final upgraded = await repository.listMessages('legacy-conversation');
      expect(upgraded.single.resultItems, hasLength(1));
      expect(
        upgraded.single.resultItems.single.action,
        AgentResultAction.openMedia,
      );
      expect(upgraded.single.resultItems.single.mediaId, 'media-1');
    },
  );

  test(
    'v6 to current preserves profiles and adds richer probe columns',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'filmly-intelligence-v6-migration-',
      );
      final file = File('${directory.path}/intelligence.sqlite');

      final legacy = sqlite.sqlite3.open(file.path);
      legacy.execute('''
      CREATE TABLE media_technical_profiles (
        id TEXT NOT NULL PRIMARY KEY,
        asset_id TEXT NOT NULL,
        media_id TEXT NULL,
        status TEXT NOT NULL DEFAULT 'succeeded',
        container TEXT NULL,
        duration_ms INTEGER NULL,
        video_codec TEXT NULL,
        width INTEGER NULL,
        height INTEGER NULL,
        pixel_format TEXT NULL,
        color_transfer TEXT NULL,
        bit_depth INTEGER NULL,
        audio_tracks_json TEXT NOT NULL DEFAULT '[]',
        subtitle_tracks_json TEXT NOT NULL DEFAULT '[]',
        error TEXT NULL,
        probed_at TEXT NOT NULL
      )
    ''');
      legacy.execute('''
      INSERT INTO media_technical_profiles (
        id,
        asset_id,
        media_id,
        status,
        container,
        duration_ms,
        video_codec,
        width,
        height,
        pixel_format,
        color_transfer,
        bit_depth,
        audio_tracks_json,
        subtitle_tracks_json,
        error,
        probed_at
      ) VALUES (
        'legacy-profile',
        'legacy-asset',
        'legacy-media',
        'succeeded',
        'matroska',
        60000,
        'hevc',
        1920,
        1080,
        'yuv420p10le',
        'smpte2084',
        10,
        '[]',
        '[]',
        NULL,
        '2026-07-24T12:00:00.000'
      )
    ''');
      legacy.execute('PRAGMA user_version = 6');
      legacy.close();

      final database = IntelligenceDatabase(NativeDatabase(file));
      addTearDown(() async {
        await database.close();
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });

      final columns = await database
          .customSelect('PRAGMA table_info(media_technical_profiles)')
          .get();
      expect(
        columns.map((row) => row.read<String>('name')),
        containsAll([
          'probe_version',
          'video_profile',
          'video_level',
          'color_primaries',
          'color_space',
          'bit_rate',
          'frame_rate',
          'attachments_json',
        ]),
      );

      final preserved = await database
          .customSelect(
            'SELECT id, video_codec, probe_version, attachments_json '
            'FROM media_technical_profiles WHERE id = ?',
            variables: [Variable.withString('legacy-profile')],
          )
          .getSingle();
      expect(preserved.read<String>('id'), 'legacy-profile');
      expect(preserved.read<String>('video_codec'), 'hevc');
      expect(preserved.read<int>('probe_version'), 1);
      expect(preserved.read<String>('attachments_json'), '[]');
    },
  );
}
