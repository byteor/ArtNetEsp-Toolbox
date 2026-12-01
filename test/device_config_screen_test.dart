import 'package:artnet_app/features/device_config/data/device_config_client.dart';
import 'package:artnet_app/features/device_config/data/device_config_providers.dart';
import 'package:artnet_app/features/device_config/data/device_credentials_store.dart';
import 'package:artnet_app/features/device_config/domain/device_config_model.dart';
import 'package:artnet_app/features/device_config/domain/dmx_preset.dart';
import 'package:artnet_app/features/device_config/presentation/device_config_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

DeviceFullConfig _config({
  String host = 'OLD',
  bool ota = false,
  int? droppedWrites,
  bool authEnabled = false,
  String authPass = '',
}) =>
    DeviceFullConfig.fromJson({
      'host': host,
      'universe': 0,
      'hw': {
        'freq': 600,
        'authEnabled': authEnabled,
        'authUser': 'admin',
        'authPass': authPass,
      },
      'dmx': [
        {'channel': 1, 'type': 'BINARY', 'pin': 2, 'level': 'HIGH'},
      ],
      'info': {
        'id': 'd6d8',
        'chip': 'ESP32',
        'version': '2026.2.0',
        'max_dmx_devices': 8,
        'ota': ota,
        if (droppedWrites case int v) 'dmx_dropped_writes': v,
      },
    });

class _FakeClient extends DeviceConfigClient {
  _FakeClient(this._cfg);
  DeviceFullConfig _cfg;
  Map<String, dynamic>? lastPayload;

  /// null = firmware without preset support (GET /preset fails).
  Map<int, int>? preset;
  Map<int, int>? lastSavedPreset;

  @override
  Future<Map<int, int>> getPreset(String h, int p,
      {DeviceCredentials? creds}) async {
    final v = preset;
    if (v == null) throw const DeviceConfigException('HTTP 404 from /preset');
    return v;
  }

  @override
  Future<Map<int, int>> savePreset(String h, int p, Map<int, int> value,
      {DeviceCredentials? creds}) async {
    lastSavedPreset = value;
    preset = parseDmxPreset(dmxPresetToJson(value));
    return preset!;
  }

  @override
  Future<DeviceFullConfig> getConfig(String h, int p,
          {DeviceCredentials? creds}) async =>
      _cfg;
  @override
  Future<DeviceStatus> getStatus(String h, int p,
          {DeviceCredentials? creds}) async =>
      DeviceStatus(info: _cfg.info, needReboot: _cfg.needReboot);
  @override
  Future<DeviceFullConfig> postConfigSection(
      String h, int p, Map<String, dynamic> payload,
      {DeviceCredentials? creds}) async {
    lastPayload = payload;
    _cfg = _cfg.copyWith(
        host: payload['host'] as String? ?? _cfg.host, needReboot: true);
    return _cfg;
  }
}

class _FakeStore implements DeviceCredentialStore {
  _FakeStore({this.defaultCredentials});
  @override
  DeviceCredentials? defaultCredentials;
  final Map<String, DeviceCredentials> _hosts = {};
  @override
  DeviceCredentials? rememberedFor(String host) => _hosts[host];
  @override
  void setDefault(DeviceCredentials? creds) => defaultCredentials = creds;
  @override
  void remember(String host, DeviceCredentials creds) => _hosts[host] = creds;
}

/// Always answers 401 on a mutating call, so every credential candidate fails.
class _AuthRejectClient extends _FakeClient {
  _AuthRejectClient(super.cfg);
  @override
  Future<DeviceFullConfig> postConfigSection(
          String h, int p, Map<String, dynamic> payload,
          {DeviceCredentials? creds}) async =>
      throw const DeviceAuthException();
}

Future<void> _pumpLoaded(
  WidgetTester tester,
  _FakeClient fake, {
  DeviceCredentialStore? store,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        deviceConfigClientProvider.overrideWithValue(fake),
        deviceCredentialStoreProvider.overrideWithValue(store ?? _FakeStore()),
      ],
      child: const MaterialApp(
        home: DeviceConfigScreen(target: (host: '10.0.0.5', port: 80)),
      ),
    ),
  );
  await tester.pump(); // flush load() microtasks
  await tester.pump(const Duration(milliseconds: 20));
}

/// Opens the System tab and expands the Advanced tile. Callers must first
/// enlarge the test surface so all Advanced children fit on screen.
Future<void> _openAdvanced(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(Tab, 'System')); // System
  await tester.pump();
  await tester.pump(const Duration(seconds: 1)); // finish the tab animation
  await tester.tap(find.text('Advanced'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300)); // expansion animation
}

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 2800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('loads and shows the four tabs + general fields', (tester) async {
    await _pumpLoaded(tester, _FakeClient(_config()));

    expect(find.text('General'), findsOneWidget);
    expect(find.text('Devices'), findsOneWidget);
    expect(find.text('Preset'), findsOneWidget);
    expect(find.text('System'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Hostname'), findsOneWidget);
    // Not dirty yet → save button reads "Saved".
    expect(find.widgetWithText(FilledButton, 'Saved'), findsOneWidget);

    await tester.pumpWidget(const SizedBox()); // dispose → cancel poll timer
  });

  testWidgets('editing hostname + Save posts the general section and toasts',
      (tester) async {
    final fake = _FakeClient(_config());
    await _pumpLoaded(tester, fake);

    await tester.enterText(
        find.widgetWithText(TextField, 'Hostname'), 'NEW-NAME');
    await tester.pump();

    final save = find.widgetWithText(FilledButton, 'Save');
    expect(save, findsOneWidget); // dirty → enabled "Save"
    await tester.tap(save);
    await tester.pump(); // run the (fast) fake save
    await tester.pump(); // surface the SnackBar

    expect(fake.lastPayload?['host'], 'NEW-NAME');
    expect(find.text('Saved — reboot required'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a 401 reveals the auth banner prefilled from default creds',
      (tester) async {
    await _pumpLoaded(
      tester,
      _AuthRejectClient(_config()),
      store: _FakeStore(defaultCredentials: const DeviceCredentials('admin', 'pw')),
    );

    await tester.enterText(
        find.widgetWithText(TextField, 'Hostname'), 'NN');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pump(); // run the failing save (tries default creds)
    await tester.pump(); // surface the banner

    expect(find.textContaining('default credentials were rejected'),
        findsOneWidget);
    // The banner's username field is seeded from the Settings default.
    expect(find.text('admin'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Devices tab renders a card with type-driven fields',
      (tester) async {
    await _pumpLoaded(tester, _FakeClient(_config()));

    await tester.tap(find.widgetWithText(Tab, 'Devices')); // Devices
    await tester.pump(); // process the tap → start the tab animation
    await tester.pump(const Duration(seconds: 1)); // finish the animation
    // (can't pumpAndSettle: the 5 s status poll keeps the scheduler busy.)

    expect(find.text('Device 1'), findsOneWidget);
    // BINARY shows threshold; pulse (DIMMER-only) is hidden.
    expect(find.widgetWithText(TextField, 'On/off threshold (0–255)'),
        findsOneWidget);
    expect(find.widgetWithText(TextField, 'Strobe pulse'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('System tab shows the OTA URL as a tappable hyperlink',
      (tester) async {
    await _pumpLoaded(tester, _FakeClient(_config(ota: true)));

    await tester.tap(find.widgetWithText(Tab, 'System')); // System
    await tester.pump(); // process the tap → start the tab animation
    await tester.pump(const Duration(seconds: 1)); // finish the animation

    // The firmware-updater tile is present and the whole tile is tappable.
    final tile = tester.widget<ListTile>(
      find.widgetWithText(ListTile, 'Firmware updater'),
    );
    expect(tile.onTap, isNotNull);
    // The OTA URL is rendered as part of the (linkified) subtitle.
    expect(
      find.textContaining('http://OLD.local/update', findRichText: true),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('header shows DMX drops when the device reports them (2.0 §5)',
      (tester) async {
    await _pumpLoaded(tester, _FakeClient(_config(droppedWrites: 7)));
    expect(find.textContaining('DMX drops: 7'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('header hides DMX drops when absent (1.x / no DMX port)',
      (tester) async {
    await _pumpLoaded(tester, _FakeClient(_config()));
    expect(find.textContaining('DMX drops'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('password field never shows the fetched hw.authPass (2.0 §1)',
      (tester) async {
    _useTallSurface(tester);
    await _pumpLoaded(
        tester, _FakeClient(_config(authEnabled: true, authPass: 'stored-pw')));
    await _openAdvanced(tester);

    final field =
        tester.widget<TextField>(find.widgetWithText(TextField, 'Password'));
    expect(field.controller!.text, isEmpty);
    expect(find.text('stored-pw'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a typed-but-unsaved password survives a tab switch visibly',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeClient(_config(authEnabled: true, authPass: 'stored-pw'));
    await _pumpLoaded(tester, fake);
    await _openAdvanced(tester);

    await tester.enterText(
        find.widgetWithText(TextField, 'Password'), 'pending-pw');
    await tester.pump();

    await tester.tap(find.widgetWithText(Tab, 'General')); // away to General
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    // Back to System. Don't re-tap 'Advanced': TabBarView keeps every tab's
    // page mounted (it isn't an IndexedStack, but it doesn't dispose
    // off-screen pages either), so the Advanced tile is still expanded —
    // a second tap would collapse it instead of opening it.
    await tester.tap(find.widgetWithText(Tab, 'System')); // System
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final field =
        tester.widget<TextField>(find.widgetWithText(TextField, 'Password'));
    expect(field.controller!.text, 'pending-pw'); // pending change stays visible

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'a typed-but-unsaved password survives toggling auth off then on',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeClient(_config(authEnabled: true, authPass: 'stored-pw'));
    await _pumpLoaded(tester, fake);
    await _openAdvanced(tester);

    await tester.enterText(
        find.widgetWithText(TextField, 'Password'), 'pending-pw');
    await tester.pump();

    // Off, then back on: the Password field is removed from the tree and a
    // brand-new instance is added, forcing a real remount.
    await tester.tap(find.text('Require HTTP authentication for changes'));
    await tester.pump();
    await tester.tap(find.text('Require HTTP authentication for changes'));
    await tester.pump();

    final field =
        tester.widget<TextField>(find.widgetWithText(TextField, 'Password'));
    expect(field.controller!.text, 'pending-pw'); // pending change stays visible

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('saving without touching the password round-trips the fetched value',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeClient(_config(authEnabled: true, authPass: 'stored-pw'));
    await _pumpLoaded(tester, fake);
    await _openAdvanced(tester);

    await tester.enterText(
        find.widgetWithText(TextField, 'Status LED pin'), '4');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save advanced'));
    await tester.pump();
    await tester.pump();

    final hw = fake.lastPayload?['hw'] as Map<String, dynamic>?;
    expect(hw?['ledPin'], 4);
    // 1.x: harmless re-send of the real password; 2.0: "" = "unchanged".
    expect(hw?['authPass'], 'stored-pw');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('typing a new password sends it in the hw payload', (tester) async {
    _useTallSurface(tester);
    final fake = _FakeClient(_config(authEnabled: true, authPass: 'stored-pw'));
    await _pumpLoaded(tester, fake);
    await _openAdvanced(tester);

    await tester.enterText(
        find.widgetWithText(TextField, 'Password'), 'brand-new');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save advanced'));
    await tester.pump();
    await tester.pump();

    expect((fake.lastPayload?['hw'] as Map?)?['authPass'], 'brand-new');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('turning auth off is the "remove password" path (2.0 §1)',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeClient(_config(authEnabled: true, authPass: 'stored-pw'));
    await _pumpLoaded(tester, fake);
    await _openAdvanced(tester);

    await tester
        .tap(find.text('Require HTTP authentication for changes'));
    await tester.pump();
    expect(find.widgetWithText(TextField, 'Password'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Save advanced'));
    await tester.pump();
    await tester.pump();
    expect((fake.lastPayload?['hw'] as Map?)?['authEnabled'], false);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an invalid pin for the chip shows an inline warning (2.0 §3)',
      (tester) async {
    // ESP8266: GPIO 6 is a flash pin — the device would disable this entry.
    final cfg = DeviceFullConfig.fromJson({
      'host': 'OLD',
      'universe': 0,
      'hw': {'freq': 600},
      'dmx': [
        {'channel': 1, 'type': 'BINARY', 'pin': 6, 'level': 'HIGH'},
      ],
      'info': {
        'id': 'x',
        'chip': 'ESP8266',
        'version': '2026.2.0',
        'max_dmx_devices': 4,
      },
    });
    await _pumpLoaded(tester, _FakeClient(cfg));

    await tester.tap(find.widgetWithText(Tab, 'Devices')); // Devices
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.textContaining('not usable on ESP8266'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  DeviceFullConfig fxConfig(List<Map<String, dynamic>> dmx) =>
      DeviceFullConfig.fromJson({
        'host': 'n',
        'hw': {'ledPin': 2, 'buttonPin': 0},
        'dmx': dmx,
        'info': {
          'chip': 'ESP8266',
          'max_dmx_devices': 4,
          'strip_effects': [
            {
              'value': 2,
              'id': 'fire',
              'name': 'Fire',
              'params': [
                {'key': 'sparking', 'label': 'Sparking', 'min': 0, 'max': 255, 'default': 120},
              ],
            },
          ],
          'strip_pins': [3, 2, 1],
          'max_strips': 1,
          'dmx_effects': [
            {'value': 1, 'id': 'blink', 'name': 'Blink', 'params': []},
          ],
          'preset_active': true,
        },
      });

  Future<void> openTab(WidgetTester tester, String name) async {
    await tester.tap(find.widgetWithText(Tab, name));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(); // render async loads kicked off by the tab
  }

  testWidgets('STRIP card shows strip fields, pin choices and effect settings',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeClient(fxConfig([
      {'channel': 1, 'type': 'STRIP', 'pin': 2, 'length': 90, 'colorOrder': 'RGB'},
    ]));
    await _pumpLoaded(tester, fake);
    await openTab(tester, 'Devices');

    expect(find.text('LED strip'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'LED count (1–300)'), findsOneWidget);
    expect(find.text('RGB'), findsOneWidget);
    // Pin 2 is hw.ledPin → reserved-pin warning (STRIP rule 3).
    expect(find.textContaining('status LED or button pin'), findsOneWidget);

    await tester.tap(find.text('Effect settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Fire — DMX value 2'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Sparking'), '60');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save devices'));
    await tester.pump();
    final posted = (fake.lastPayload!['dmx'] as List).single as Map;
    expect(posted['effects'], {
      'fire': {'sparking': 60},
    });
    expect(posted['length'], 90);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('DMX_EFFECT uses "Input channel" and warns next to a REPEATER',
      (tester) async {
    _useTallSurface(tester);
    await _pumpLoaded(
        tester,
        _FakeClient(fxConfig([
          {'channel': 1, 'type': 'REPEATER'},
          {'channel': 10, 'type': 'DMX_EFFECT'},
        ])));
    await openTab(tester, 'Devices');

    expect(find.widgetWithText(TextField, 'Input channel (1–512)'),
        findsOneWidget);
    expect(find.textContaining('REPEATER owns the DMX output'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pre-2.1 firmware does not offer STRIP or DMX effect',
      (tester) async {
    await _pumpLoaded(tester, _FakeClient(_config()));
    await openTab(tester, 'Devices');
    await tester.tap(find.text('Relay (BINARY)'));
    await tester.pumpAndSettle();
    expect(find.text('LED strip'), findsNothing);
    expect(find.text('DMX effect'), findsNothing);
    expect(find.text('Servo'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Preset tab loads, edits and saves (2.3 §5.6)', (tester) async {
    _useTallSurface(tester);
    final fake = _FakeClient(fxConfig([
      {'channel': 1, 'type': 'BINARY'},
    ]))
      ..preset = {2: 11, 1: 33};
    await _pumpLoaded(tester, fake);
    await openTab(tester, 'Preset');

    expect(find.text('Active now: no Art-Net is coming in.'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'DMX channel'), findsNWidgets(2));
    expect(find.widgetWithText(FilledButton, 'Saved'), findsOneWidget);

    await tester.tap(find.text('Add channel'));
    await tester.pump();
    await tester.enterText(
        find.widgetWithText(TextField, 'Value (0–255)').last, '300');
    await tester.pump();
    expect(find.text('Value for channel 3 must be 0-255'), findsOneWidget);
    await tester.enterText(
        find.widgetWithText(TextField, 'Value (0–255)').last, '7');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save preset'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.lastSavedPreset, {1: 33, 2: 11, 3: 7});
    expect(find.text('Preset saved'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Preset tab on firmware without preset support', (tester) async {
    await _pumpLoaded(tester, _FakeClient(_config()));
    await openTab(tester, 'Preset');
    expect(find.textContaining('may not support presets'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
