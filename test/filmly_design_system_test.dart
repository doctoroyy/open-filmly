import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/app.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/models/app_config.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/widgets/filmly_design.dart';

void main() {
  group('FilmlyThemeTokens & AppConfig.themeMode', () {
    test('default cinemaDark and editorialLight expose bespoke palette tokens', () {
      const dark = FilmlyThemeTokens.cinemaDark;
      expect(dark.isDark, isTrue);
      expect(dark.canvas, const Color(0xFF0A0B0E));
      expect(dark.accent, const Color(0xFFE89B3C));

      const light = FilmlyThemeTokens.editorialLight;
      expect(light.isDark, isFalse);
      expect(light.canvas, const Color(0xFFF5F0E7));
      expect(light.accent, const Color(0xFFC45B33));
      expect(light.dockBackground, const Color(0xEB1A1714));
    });

    test('AppConfig serializes and restores dark / light / system themeMode', () {
      const defaults = AppConfig();
      expect(defaults.themeMode, 'dark');

      for (final mode in const ['dark', 'light', 'system']) {
        final cfg = defaults.copyWith(themeMode: mode);
        final decoded = AppConfig.fromJson(cfg.toJson());
        expect(decoded.themeMode, mode);
        expect(
          FilmlyThemePreference.fromStorage(decoded.themeMode).storageValue,
          mode,
        );
      }
      expect(
        FilmlyThemePreference.fromStorage('unknown'),
        FilmlyThemePreference.dark,
      );
    });

    testWidgets('OpenFilmlyApp defaults to cinemaDark and switches to editorialLight', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWithValue(db)],
          child: const OpenFilmlyApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(FilmlyThemeTokens.active.isDark, isTrue);
      expect(FilmlyThemeTokens.active.canvas, const Color(0xFF0A0B0E));

      final ctx = tester.element(find.byType(Navigator).first);
      final container = ProviderScope.containerOf(ctx);
      final current = container.read(configProvider).value ?? const AppConfig();
      await container
          .read(configProvider.notifier)
          .save(current.copyWith(themeMode: 'light'));
      await tester.pumpAndSettle();

      expect(FilmlyThemeTokens.active.isDark, isFalse);
      expect(FilmlyThemeTokens.active.canvas, const Color(0xFFF5F0E7));
    });
  });

  group('Custom Design Components', () {
    testWidgets('FilmlyFloatingDock renders 4 tabs and fires onSelect', (
      tester,
    ) async {
      var selected = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildFilmlyTheme(FilmlyThemeTokens.cinemaDark),
          home: Scaffold(
            bottomNavigationBar: StatefulBuilder(
              builder: (context, setState) {
                return FilmlyFloatingDock(
                  selectedIndex: selected,
                  onSelect: (index) => setState(() => selected = index),
                );
              },
            ),
          ),
        ),
      );

      for (var i = 0; i < 4; i++) {
        expect(find.byKey(Key('dock_tab_$i')), findsOneWidget);
      }

      await tester.tap(find.byKey(const Key('dock_tab_2')));
      await tester.pumpAndSettle();
      expect(selected, 2);

      await tester.tap(find.byKey(const Key('dock_tab_3')));
      await tester.pumpAndSettle();
      expect(selected, 3);
    });

    testWidgets('FilmlySwitch, FilmlySwitchTile, and FilmlySegmentedControl update state', (
      tester,
    ) async {
      var switchValue = false;
      var tileValue = true;
      var themeValue = FilmlyThemePreference.dark;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildFilmlyTheme(FilmlyThemeTokens.cinemaDark),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return Column(
                  children: [
                    FilmlySwitch(
                      key: const Key('test_switch'),
                      value: switchValue,
                      onChanged: (v) => setState(() => switchValue = v),
                    ),
                    FilmlySwitchTile(
                      key: const Key('test_switch_tile'),
                      title: '字幕同步',
                      value: tileValue,
                      onChanged: (v) => setState(() => tileValue = v),
                    ),
                    FilmlySegmentedControl<FilmlyThemePreference>(
                      key: const Key('test_segmented'),
                      value: themeValue,
                      options: const [
                        FilmlySegmentOption(
                          itemKey: Key('seg_dark'),
                          value: FilmlyThemePreference.dark,
                          label: '暗夜',
                        ),
                        FilmlySegmentOption(
                          itemKey: Key('seg_light'),
                          value: FilmlyThemePreference.light,
                          label: '暖纸',
                        ),
                      ],
                      onChanged: (v) => setState(() => themeValue = v),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('test_switch')));
      await tester.pumpAndSettle();
      expect(switchValue, isTrue);

      await tester.tap(find.byKey(const Key('test_switch_tile')));
      await tester.pumpAndSettle();
      expect(tileValue, isFalse);

      await tester.tap(find.byKey(const Key('seg_light')));
      await tester.pumpAndSettle();
      expect(themeValue, FilmlyThemePreference.light);
    });
  });
}
