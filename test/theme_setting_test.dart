import 'package:artnet_app/app.dart';
import 'package:artnet_app/core/network/network_change_providers.dart';
import 'package:artnet_app/core/network/network_info.dart';
import 'package:artnet_app/core/network/network_providers.dart';
import 'package:artnet_app/core/settings/app_settings.dart';
import 'package:artnet_app/core/settings/settings_providers.dart';
import 'package:artnet_app/core/settings/shared_prefs_settings_repository.dart';
import 'package:artnet_app/features/settings/presentation/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<SharedPreferences> _prefs([Map<String, Object> values = const {}]) {
  SharedPreferences.setMockInitialValues(values);
  return SharedPreferences.getInstance();
}

void main() {
  group('themeMode persistence', () {
    test('defaults to Auto (system)', () async {
      expect(const AppSettings().themeMode, ThemeMode.system);
      final repo = SharedPrefsSettingsRepository(await _prefs());
      expect((await repo.load()).themeMode, ThemeMode.system);
    });

    test('round-trips every mode', () async {
      final repo = SharedPrefsSettingsRepository(await _prefs());
      for (final m in ThemeMode.values) {
        await repo.save(AppSettings(themeMode: m));
        expect((await repo.load()).themeMode, m);
      }
    });

    test('unknown stored values fall back to Auto', () async {
      for (final v in ['blue', 'DARK', '', '3']) {
        final repo = SharedPrefsSettingsRepository(
          await _prefs({'theme_mode': v}),
        );
        expect((await repo.load()).themeMode, ThemeMode.system, reason: v);
      }
    });

    test('a non-string stored value falls back to Auto', () async {
      final repo = SharedPrefsSettingsRepository(
        await _prefs({'theme_mode': 2}),
      );
      expect((await repo.load()).themeMode, ThemeMode.system);
    });

    test('copyWith keeps or replaces themeMode', () {
      const s = AppSettings(themeMode: ThemeMode.dark);
      expect(s.copyWith(debugLogging: true).themeMode, ThemeMode.dark);
      expect(s.copyWith(themeMode: ThemeMode.light).themeMode, ThemeMode.light);
    });
  });

  testWidgets('MaterialApp follows the theme setting', (tester) async {
    final prefs = await _prefs();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        initialSettingsProvider.overrideWithValue(const AppSettings()),
        localNetworkStatusProvider.overrideWith(
          (ref) async => const LocalNetworkStatus(ipAddress: '192.168.1.10'),
        ),
        networkChangeDetectorProvider.overrideWith(
          (ref) => const Stream<LocalNetworkStatus>.empty(),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const ArtNetApp()),
    );
    await tester.pump();

    MaterialApp app() => tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app().themeMode, ThemeMode.system);
    for (final m in [ThemeMode.dark, ThemeMode.light, ThemeMode.system]) {
      await container.read(settingsProvider.notifier).setThemeMode(m);
      await tester.pump();
      expect(app().themeMode, m);
    }

    await container
        .read(settingsProvider.notifier)
        .setThemeMode(ThemeMode.dark);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1)); // theme animation
    expect(
      Theme.of(tester.element(find.byType(RootShell))).brightness,
      Brightness.dark,
    );
  });

  group('Settings screen theme selector', () {
    Future<ProviderContainer> pumpSettings(WidgetTester tester) async {
      final prefs = await _prefs();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          initialSettingsProvider.overrideWithValue(const AppSettings()),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      return container;
    }

    testWidgets('switches Auto, Light and Dark and persists', (tester) async {
      final container = await pumpSettings(tester);
      final selector = find.byKey(const Key('theme-mode'));
      await tester.scrollUntilVisible(
        selector,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Auto follows the system setting.'), findsOneWidget);
      expect(tester.widget<SegmentedButton<ThemeMode>>(selector).selected, {
        ThemeMode.system,
      });

      for (final (label, m) in [
        ('Dark', ThemeMode.dark),
        ('Light', ThemeMode.light),
        ('Auto', ThemeMode.system),
      ]) {
        await tester.tap(
          find.descendant(of: selector, matching: find.text(label)),
        );
        await tester.pump();
        expect(container.read(settingsProvider).themeMode, m);
        expect(tester.widget<SegmentedButton<ThemeMode>>(selector).selected, {
          m,
        });
        expect(
          container.read(sharedPreferencesProvider).getString('theme_mode'),
          m.name,
        );
      }
    });

    testWidgets('fits a 320 dp wide phone', (tester) async {
      tester.view.physicalSize = const Size(320, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpSettings(tester);
      final selector = find.byKey(const Key('theme-mode'));
      await tester.scrollUntilVisible(
        selector,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(selector, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
