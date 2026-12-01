// Contract 2.1.0–2.3.0 (STRIP, DMX_EFFECT, default DMX preset).
import 'dart:convert';
import 'dart:io';

import 'package:artnet_app/features/device_config/data/device_config_client.dart';
import 'package:artnet_app/features/device_config/data/device_config_providers.dart';
import 'package:artnet_app/features/device_config/data/device_credentials_store.dart';
import 'package:artnet_app/features/device_config/data/device_preset_providers.dart';
import 'package:artnet_app/features/device_config/domain/device_config_model.dart';
import 'package:artnet_app/features/device_config/domain/device_rules.dart';
import 'package:artnet_app/features/device_config/domain/dmx_preset.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _fireFx = {
  'value': 2,
  'id': 'fire',
  'name': 'Fire',
  'params': [
    {'key': 'sparking', 'label': 'Sparking', 'min': 0, 'max': 255, 'default': 120},
    {'key': 'cooling', 'label': 'Cooling', 'min': 20, 'max': 100, 'default': 55},
  ],
};

Map<String, dynamic> _info({bool strip = true, bool dmxFx = true}) => {
      'id': 'd6d8',
      'chip': 'ESP8266',
      'max_dmx_devices': 4,
      if (strip) ...{
        'strip_effects': [
          {'value': 1, 'id': 'spark', 'name': 'Spark', 'params': []},
          _fireFx,
        ],
        'strip_pins': [3, 2, 1],
        'max_strips': 1,
      },
      if (dmxFx)
        'dmx_effects': [
          {
            'value': 1,
            'id': 'blink',
            'name': 'Blink',
            'params': [
              {'key': 'rate', 'label': 'Rate', 'min': 1, 'max': 50, 'default': 10},
            ],
          },
        ],
      'preset_channels': 2,
      'preset_active': true,
    };

Future<void> _until(bool Function() cond,
    {Duration timeout = const Duration(seconds: 3)}) async {
  final sw = Stopwatch()..start();
  while (!cond() && sw.elapsed < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('DmxType 2.1/2.2 wire strings (§6.4)', () {
    test('STRIP and DMX_EFFECT round-trip', () {
      expect(DmxType.fromWire('STRIP'), DmxType.strip);
      expect(DmxType.fromWire('dmx_effect'), DmxType.dmxEffect);
      expect(DmxType.strip.wire, 'STRIP');
      expect(DmxType.dmxEffect.wire, 'DMX_EFFECT');
    });

    test('field visibility (§7.3)', () {
      expect(DmxType.strip.showsPin, isTrue);
      expect(DmxType.strip.showsLevel, isFalse);
      expect(DmxType.strip.showsStripFields, isTrue);
      expect(DmxType.strip.showsEffects, isTrue);
      expect(DmxType.dmxEffect.showsPin, isFalse);
      expect(DmxType.dmxEffect.showsLevel, isFalse);
      expect(DmxType.dmxEffect.showsEffects, isTrue);
      expect(DmxType.dmxEffect.showsBlackout, isTrue);
      expect(DmxType.dmxEffect.showsStripFields, isFalse);
      expect(DmxType.binary.showsEffects, isFalse);
    });
  });

  group('DmxDevice STRIP keys (§6.3)', () {
    test('missing keys parse with defaults (old configs)', () {
      final d = DmxDevice.fromJson({'channel': 1, 'type': 'BINARY'});
      expect(d.length, 60);
      expect(d.colorOrder, 'GRB');
      expect(d.effects, isEmpty);
    });

    test('length clamps to 1..300 and unknown colorOrder reads GRB', () {
      expect(DmxDevice.fromJson({'length': 0}).length, 1);
      expect(DmxDevice.fromJson({'length': 9999}).length, 300);
      expect(DmxDevice.fromJson({'colorOrder': 'XYZ'}).colorOrder, 'GRB');
      expect(DmxDevice.fromJson({'colorOrder': 'bgr'}).colorOrder, 'BGR');
    });

    test('effects keep integer values only and drop garbage', () {
      final d = DmxDevice.fromJson({
        'effects': {
          'fire': {'sparking': 60, 'cooling': 'hot', 'x': 1.5},
          'junk': 5,
          'empty': <String, dynamic>{},
          'spark': {'speed': 3},
        },
      });
      expect(d.effects, {
        'fire': {'sparking': 60},
        'spark': {'speed': 3},
      });
    });

    test('toJson always has length/colorOrder; effects only when non-empty',
        () {
      final plain = const DmxDevice().toJson();
      expect(plain['length'], 60);
      expect(plain['colorOrder'], 'GRB');
      expect(plain.containsKey('effects'), isFalse);

      final fx = const DmxDevice(effects: {
        'spark': {'b': 2, 'a': 1},
        'fire': {'sparking': 60},
      }).toJson();
      // Keys sorted so posted-vs-reread comparisons are order-independent.
      expect(jsonEncode(fx['effects']),
          '{"fire":{"sparking":60},"spark":{"a":1,"b":2}}');
    });
  });

  group('info 2.1–2.3 keys (§6.5)', () {
    test('parses effect catalogues, strip pins, limits and preset status', () {
      final i = DeviceRuntimeInfo.fromJson(_info());
      expect(i.stripEffects!.map((e) => e.id), ['spark', 'fire']);
      final fire = i.stripEffects![1];
      expect(fire.value, 2);
      expect(fire.name, 'Fire');
      expect(fire.params.map((p) => p.key), ['sparking', 'cooling']);
      expect(fire.params[1].min, 20);
      expect(fire.params[1].defaultValue, 55);
      expect(i.stripPins, [3, 2, 1]);
      expect(i.maxStrips, 1);
      expect(i.dmxEffects!.single.id, 'blink');
      expect(i.presetChannels, 2);
      expect(i.presetActive, isTrue);
    });

    test('absent on older firmware → null', () {
      final i = DeviceRuntimeInfo.fromJson(
          _info(strip: false, dmxFx: false)..remove('preset_channels')
            ..remove('preset_active'));
      expect(i.stripEffects, isNull);
      expect(i.stripPins, isNull);
      expect(i.maxStrips, isNull);
      expect(i.dmxEffects, isNull);
      expect(i.presetChannels, isNull);
      expect(i.presetActive, isNull);
    });

    test('malformed catalogue entries are skipped, never thrown', () {
      final i = DeviceRuntimeInfo.fromJson({
        'strip_effects': [
          'nope',
          {'id': 'x'}, // no value
          {'value': 3, 'id': 'ok', 'name': 'OK', 'params': 'bad'},
          {
            'value': 4,
            'id': 'p',
            'name': 'P',
            'params': [
              {'key': 'k', 'label': 'K', 'min': 0, 'max': 9, 'default': 1},
              {'label': 'no key'},
            ],
          },
        ],
        'strip_pins': [1, 'two', 3],
      });
      expect(i.stripEffects!.map((e) => e.id), ['ok', 'p']);
      expect(i.stripEffects![0].params, isEmpty);
      expect(i.stripEffects![1].params.single.key, 'k');
      expect(i.stripPins, [1, 3]);
    });
  });

  group('device rules (§6.3 / §7.3)', () {
    final info = DeviceRuntimeInfo.fromJson(_info());

    test('type options depend on discovered catalogues', () {
      expect(availableDmxTypes(info), [
        DmxType.binary,
        DmxType.dimmer,
        DmxType.servo,
        DmxType.repeater,
        DmxType.strip,
        DmxType.dmxEffect,
        DmxType.disabled,
      ]);
      final old = DeviceRuntimeInfo.fromJson(_info(strip: false, dmxFx: false));
      expect(availableDmxTypes(old), isNot(contains(DmxType.strip)));
      expect(availableDmxTypes(old), isNot(contains(DmxType.dmxEffect)));
      // The current type is always offered so the dropdown never breaks.
      expect(availableDmxTypes(old, current: DmxType.strip),
          contains(DmxType.strip));
    });

    test('switching to STRIP picks strip_pins[0]', () {
      final d = changeDmxType(
          const DmxDevice(type: DmxType.binary, pin: 14), DmxType.strip, info);
      expect(d.type, DmxType.strip);
      expect(d.pin, 3);
      final noPins = changeDmxType(const DmxDevice(pin: 14), DmxType.strip,
          DeviceRuntimeInfo.fromJson({'strip_effects': []}));
      expect(noPins.pin, 14);
      expect(changeDmxType(const DmxDevice(pin: 14), DmxType.servo, info).pin,
          14);
    });

    test('strip limit and repeater/effect conflict', () {
      const strip = DmxDevice(type: DmxType.strip, pin: 3);
      expect(stripLimitHit([strip], info), isTrue);
      expect(stripsOverLimit([strip], info), isFalse);
      expect(stripsOverLimit([strip, strip], info), isTrue);
      expect(stripLimitHit([], info), isFalse);
      expect(
          stripLimitHit(
              [strip], DeviceRuntimeInfo.fromJson(_info()..remove('max_strips'))),
          isFalse);

      expect(
          dmxEffectsBlockedByRepeater(const [
            DmxDevice(type: DmxType.repeater),
            DmxDevice(type: DmxType.dmxEffect),
          ]),
          isTrue);
      expect(
          dmxEffectsBlockedByRepeater(const [DmxDevice(type: DmxType.dmxEffect)]),
          isFalse);
    });

    test('strip pin conflicts: reserved hw pins and shared pins', () {
      const hw = HardwareConfig(ledPin: 2, buttonPin: 0);
      final devs = const [
        DmxDevice(type: DmxType.binary, pin: 5),
        DmxDevice(type: DmxType.strip, pin: 5),
        DmxDevice(type: DmxType.strip, pin: 2),
        DmxDevice(type: DmxType.disabled, pin: 7),
        DmxDevice(type: DmxType.strip, pin: 7),
      ];
      expect(stripPinIsReserved(devs[2], hw), isTrue);
      expect(stripPinIsReserved(devs[1], hw), isFalse);
      expect(stripPinSharedWith(devs, 1), 0); // device 1 (index 0) has pin 5
      expect(stripPinSharedWith(devs, 4), isNull); // DISABLED owns no pin
      expect(stripPinSharedWith(devs, 0), isNull); // only checked for STRIP
    });

    test('setEffectParam keeps only non-default values (§7.3)', () {
      final fire = DeviceRuntimeInfo.fromJson(_info()).stripEffects![1];
      final sparking = fire.params[0];
      var fx = setEffectParam(const {}, fire, sparking, 60);
      expect(fx, {
        'fire': {'sparking': 60},
      });
      fx = setEffectParam(fx, fire, fire.params[1], 30);
      expect(fx['fire'], {'sparking': 60, 'cooling': 30});
      fx = setEffectParam(fx, fire, sparking, sparking.defaultValue);
      expect(fx['fire'], {'cooling': 30});
      fx = setEffectParam(fx, fire, fire.params[1], null); // cleared input
      expect(fx, isEmpty);
    });
  });

  group('DMX preset (§5.6)', () {
    test('parse is sorted and skips invalid entries', () {
      final p = parseDmxPreset({
        '2': 11,
        '1': 33,
        '01': 5, // leading zero
        '600': 1, // out of range
        '7': 300, // value out of range
        'x': 1,
        '9': '4', // not an int
      });
      expect(p.keys, [1, 2]);
      expect(p, {1: 33, 2: 11});
    });

    test('toJson uses decimal string keys', () {
      expect(dmxPresetToJson({2: 11, 1: 33}), {'1': 33, '2': 11});
    });

    test('row validation mirrors the SPA messages', () {
      PresetRow r(String c, String v) => PresetRow(c, v);
      expect(validatePresetRows([r('1', '33'), r('2', '11')]).preset,
          {1: 33, 2: 11});
      expect(validatePresetRows([r('0', '1')]).error,
          'Channel "0" must be 1-512');
      expect(validatePresetRows([r('513', '1')]).error,
          'Channel "513" must be 1-512');
      expect(validatePresetRows([r('3', '256')]).error,
          'Value for channel 3 must be 0-255');
      expect(validatePresetRows([r('3', '')]).error,
          'Value for channel 3 must be 0-255');
      expect(validatePresetRows([r('4', '1'), r('04', '2')]).error,
          'Channel 4 is listed twice');
      expect(validatePresetRows([]).preset, isEmpty);
    });

    test('rowsFromPreset sorts; nextPresetChannel follows the highest', () {
      final rows = rowsFromPreset({5: 1, 2: 9});
      expect(rows.map((r) => r.channel), ['2', '5']);
      expect(nextPresetChannel(rows), 6);
      expect(nextPresetChannel(const []), 1);
      expect(nextPresetChannel(const [PresetRow('512', '0')]), 512);
      expect(nextPresetChannel(const [PresetRow('junk', '0')]), 1);
    });

    test('DmxInput parses defensively', () {
      final i = DmxInput.fromJson({
        'received': true,
        'age_ms': 120,
        'values': {'1': 255, '3': 9, 'bad': 1},
      });
      expect(i.received, isTrue);
      expect(i.ageMs, 120);
      expect(i.values, {1: 255, 3: 9});
      final none = DmxInput.fromJson(const {});
      expect(none.received, isFalse);
      expect(none.values, isEmpty);
    });
  });

  group('preset client (real loopback HttpServer)', () {
    late HttpServer server;
    String host = '';
    int port = 0;
    tearDown(() async => server.close(force: true));

    Future<void> start(Future<void> Function(HttpRequest) handler) async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      host = InternetAddress.loopbackIPv4.address;
      port = server.port;
      server.listen(handler);
    }

    test('GET /preset, POST /preset → 202 then re-GET', () async {
      var stored = <String, dynamic>{'1': 33};
      String? auth;
      await start((req) async {
        if (req.uri.path != '/preset') {
          req.response.statusCode = 404;
        } else if (req.method == 'POST') {
          auth = req.headers.value(HttpHeaders.authorizationHeader);
          stored = (jsonDecode(await utf8.decoder.bind(req).join()) as Map)
              .cast<String, dynamic>();
          req.response.statusCode = 202;
          req.response.write('{"status":"pending"}');
        } else {
          req.response.write(jsonEncode(stored));
        }
        await req.response.close();
      });
      final client = DeviceConfigClient();
      expect(await client.getPreset(host, port), {1: 33});
      final fresh = await client.savePreset(host, port, {4: 7, 2: 1},
          creds: const DeviceCredentials('a', 'b'));
      expect(fresh, {2: 1, 4: 7});
      expect(stored, {'2': 1, '4': 7});
      expect(auth, startsWith('Basic '));
    });

    test('400 surfaces the server error text', () async {
      await start((req) async {
        req.response.statusCode = 400;
        req.response.write('{"error":"channel 0 out of range"}');
        await req.response.close();
      });
      expect(
        () => DeviceConfigClient().savePreset(host, port, {1: 1}),
        throwsA(isA<DeviceConfigException>().having(
            (e) => e.message, 'message', 'channel 0 out of range')),
      );
    });

    test('401 on POST /preset → DeviceAuthException', () async {
      await start((req) async {
        req.response.statusCode = 401;
        await req.response.close();
      });
      expect(() => DeviceConfigClient().savePreset(host, port, {}),
          throwsA(isA<DeviceAuthException>()));
    });

    test('404 on GET /preset (pre-2.3 firmware) is a DeviceConfigException',
        () async {
      await start((req) async {
        req.response.statusCode = 404;
        req.response.write('Not found');
        await req.response.close();
      });
      expect(() => DeviceConfigClient().getPreset(host, port),
          throwsA(isA<DeviceConfigException>()));
    });

    test('GET /dmx-input', () async {
      await start((req) async {
        req.response.write(
            '{"received":true,"age_ms":5,"values":{"1":10,"512":255}}');
        await req.response.close();
      });
      final i = await DeviceConfigClient().getDmxInput(host, port);
      expect(i.values, {1: 10, 512: 255});
    });
  });

  group('DevicePresetController', () {
    const target = (host: '10.0.0.9', port: 80);

    ProviderContainer containerWith(_PresetClient client,
        {DeviceCredentialStore? store}) {
      final c = ProviderContainer(overrides: [
        deviceConfigClientProvider.overrideWithValue(client),
        deviceCredentialStoreProvider.overrideWithValue(store ?? _Store()),
      ]);
      addTearDown(c.dispose);
      c.listen(deviceConfigControllerProvider(target), (_, _) {});
      c.listen(devicePresetControllerProvider(target), (_, _) {});
      return c;
    }

    test('loads on demand, edits, validates and saves', () async {
      final client = _PresetClient()..preset = {2: 11, 1: 33};
      final c = containerWith(client);
      DevicePresetState read() => c.read(devicePresetControllerProvider(target));
      final ctrl = c.read(devicePresetControllerProvider(target).notifier);

      expect(read().loaded, isFalse);
      expect(client.getPresetCalls, 0); // no traffic until the tab asks
      await ctrl.ensureLoaded();
      expect(read().rows.map((r) => r.channel), ['1', '2']);
      expect(read().dirty, isFalse);

      ctrl.addRow();
      expect(read().rows.last, const PresetRow('3', '0'));
      expect(read().dirty, isTrue);
      ctrl.setRow(2, value: '999');
      expect(read().validation.error, 'Value for channel 3 must be 0-255');
      ctrl.setRow(2, value: '7');
      expect(read().validation.error, isNull);

      await ctrl.save();
      expect(client.preset, {1: 33, 2: 11, 3: 7});
      expect(read().dirty, isFalse);
      expect(
          c.read(deviceConfigControllerProvider(target)).toastMessage,
          'Preset saved');
    });

    test('clear posts {} and toasts', () async {
      final client = _PresetClient()..preset = {1: 1};
      final c = containerWith(client);
      final ctrl = c.read(devicePresetControllerProvider(target).notifier);
      await ctrl.ensureLoaded();
      await ctrl.clear();
      expect(client.preset, isEmpty);
      expect(c.read(devicePresetControllerProvider(target)).rows, isEmpty);
      expect(c.read(deviceConfigControllerProvider(target)).toastMessage,
          'Preset cleared');
    });

    test('capture replaces rows without saving', () async {
      final client = _PresetClient()
        ..preset = {1: 1}
        ..input = const DmxInput(received: true, ageMs: 3, values: {4: 40, 9: 90});
      final c = containerWith(client);
      final ctrl = c.read(devicePresetControllerProvider(target).notifier);
      await ctrl.ensureLoaded();
      await ctrl.capture();
      expect(c.read(devicePresetControllerProvider(target)).rows.map((r) => r.channel),
          ['4', '9']);
      expect(client.preset, {1: 1}); // not saved
      expect(c.read(deviceConfigControllerProvider(target)).toastMessage,
          'Captured 2 non-zero channels — review, then Save');

      client.input = const DmxInput(received: false, ageMs: 0, values: {});
      await ctrl.capture();
      expect(c.read(deviceConfigControllerProvider(target)).toastMessage,
          'No Art-Net received since boot — nothing to capture');
    });

    test('load failure is surfaced (pre-2.3 firmware)', () async {
      final client = _PresetClient()..failGet = true;
      final c = containerWith(client);
      final ctrl = c.read(devicePresetControllerProvider(target).notifier);
      await ctrl.ensureLoaded();
      expect(c.read(devicePresetControllerProvider(target)).loadError,
          contains('404'));
    });

    test('save retries with default credentials on 401', () async {
      final client = _PresetClient()
        ..preset = {}
        ..requiredCreds = const DeviceCredentials('admin', 'pw');
      final store =
          _Store(defaultCredentials: const DeviceCredentials('admin', 'pw'));
      final c = containerWith(client, store: store);
      await _until(() => c.read(deviceConfigControllerProvider(target)).hasData);
      final ctrl = c.read(devicePresetControllerProvider(target).notifier);
      await ctrl.ensureLoaded();
      ctrl.addRow();
      await ctrl.save();
      expect(client.preset, {1: 0});
      expect(store.remembered[target.host]?.pass, 'pw');
    });

    test('server 400 error is toasted and rows kept', () async {
      final client = _PresetClient()
        ..preset = {}
        ..saveError = 'bad preset';
      final c = containerWith(client);
      final ctrl = c.read(devicePresetControllerProvider(target).notifier);
      await ctrl.ensureLoaded();
      ctrl.addRow();
      await ctrl.save();
      expect(c.read(deviceConfigControllerProvider(target)).toastMessage,
          'bad preset');
      expect(c.read(devicePresetControllerProvider(target)).rows, hasLength(1));
      expect(c.read(devicePresetControllerProvider(target)).busy, isFalse);
    });
  });

  group('Devices save with STRIP/DMX_EFFECT', () {
    test('effects edits mark devices dirty and round-trip unchanged', () {
      final cfg = DeviceFullConfig.fromJson({
        'dmx': [
          {
            'channel': 1,
            'type': 'STRIP',
            'pin': 3,
            'length': 120,
            'colorOrder': 'RGB',
            'effects': {
              'fire': {'sparking': 60},
            },
          },
        ],
        'info': _info(),
      });
      final again = DeviceFullConfig.fromJson(
          jsonDecode(jsonEncode({...cfg.devicesPayload(), 'info': _info()}))
              as Map<String, dynamic>);
      expect(jsonEncode(again.devicesPayload()),
          jsonEncode(cfg.devicesPayload()));
      expect(cfg.dmx.single.length, 120);
      expect(cfg.dmx.single.colorOrder, 'RGB');
    });
  });
}

class _Store implements DeviceCredentialStore {
  _Store({this.defaultCredentials});
  @override
  DeviceCredentials? defaultCredentials;
  final Map<String, DeviceCredentials> remembered = {};
  @override
  DeviceCredentials? rememberedFor(String host) => remembered[host];
  @override
  void setDefault(DeviceCredentials? creds) => defaultCredentials = creds;
  @override
  void remember(String host, DeviceCredentials creds) =>
      remembered[host] = creds;
}

class _PresetClient extends DeviceConfigClient {
  Map<int, int> preset = {};
  DmxInput input = const DmxInput(received: false, ageMs: 0, values: {});
  bool failGet = false;
  String? saveError;
  DeviceCredentials? requiredCreds;
  int getPresetCalls = 0;

  final DeviceFullConfig _cfg =
      DeviceFullConfig.fromJson({'host': 'n', 'info': _info()});

  @override
  Future<DeviceFullConfig> getConfig(String h, int p,
          {DeviceCredentials? creds}) async =>
      _cfg;
  @override
  Future<DeviceStatus> getStatus(String h, int p,
          {DeviceCredentials? creds}) async =>
      DeviceStatus(info: _cfg.info, needReboot: false);
  @override
  Future<Map<int, int>> getPreset(String h, int p,
      {DeviceCredentials? creds}) async {
    getPresetCalls++;
    if (failGet) throw const DeviceConfigException('HTTP 404 from /preset');
    return Map.of(preset);
  }

  @override
  Future<Map<int, int>> savePreset(String h, int p, Map<int, int> value,
      {DeviceCredentials? creds}) async {
    final req = requiredCreds;
    if (req != null &&
        (creds == null || creds.user != req.user || creds.pass != req.pass)) {
      throw const DeviceAuthException();
    }
    if (saveError != null) throw DeviceConfigException(saveError!);
    preset = parseDmxPreset(dmxPresetToJson(value));
    return Map.of(preset);
  }

  @override
  Future<DmxInput> getDmxInput(String h, int p,
          {DeviceCredentials? creds}) async =>
      input;
}
