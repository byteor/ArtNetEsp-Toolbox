/// Dart mirror of the ArtNetEsp device config schema.
///
/// Source of truth: the firmware's `docs/API_UX_DESIGN.md` (contract v2.3.0;
/// the app stays compatible with 1.x/2.0 devices) §6. Top-level
/// read/write keys are `host`, `universe`, `hw`, `dmx`; `info`, `_needReboot`
/// and (effectively) `configVersion` are output-only. WiFi is intentionally
/// absent from the contract envelope.
///
/// See docs/DEVICE_CONFIG_PARITY.md for the UI/field mapping kept in sync with
/// the firmware contract.
library;

int _asInt(Object? v, int fallback) =>
    v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? fallback : fallback);

bool _asBool(Object? v, bool fallback) => v is bool ? v : fallback;

String _asString(Object? v, String fallback) => v is String ? v : fallback;

/// DMX device type (§6.4). Wire string is canonical; `RELAY` is a legacy alias
/// for [binary] and any unknown value maps to [disabled].
enum DmxType {
  binary('BINARY'),
  dimmer('DIMMER'),
  servo('SERVO'),
  repeater('REPEATER'),
  strip('STRIP'), // contract 2.1.0
  dmxEffect('DMX_EFFECT'), // contract 2.2.0
  disabled('DISABLED');

  const DmxType(this.wire);

  /// The canonical wire string sent to / read from the device.
  final String wire;

  static DmxType fromWire(Object? value) {
    final u = (value is String ? value : '').toUpperCase();
    if (u == 'RELAY') return DmxType.binary; // legacy alias
    for (final t in DmxType.values) {
      if (t.wire == u) return t;
    }
    return DmxType.disabled; // unrecognized → disabled
  }

  /// Field visibility per type (§6.3 / §7.3 visibility table).
  bool get showsPin =>
      this == DmxType.binary ||
      this == DmxType.dimmer ||
      this == DmxType.servo ||
      this == DmxType.strip;
  bool get showsLevel => this == DmxType.binary || this == DmxType.dimmer;
  bool get showsThreshold => this == DmxType.binary;
  bool get showsPulse => this == DmxType.dimmer;
  bool get showsMultiplier => this == DmxType.dimmer;
  bool get showsBlackout => this != DmxType.disabled;
  bool get showsStripFields => this == DmxType.strip; // length, colorOrder
  bool get showsEffects => this == DmxType.strip || this == DmxType.dmxEffect;
}

/// STRIP colour orders (§6.3); anything else reads as `GRB`.
const List<String> kColorOrders = ['RGB', 'RBG', 'GRB', 'GBR', 'BRG', 'BGR'];

/// Per-effect parameter overrides: `{effectId: {paramKey: int}}` (§6.3).
typedef EffectOverrides = Map<String, Map<String, int>>;

/// One tunable parameter of a built-in effect (§6.5 `strip_effects[].params`).
class EffectParamInfo {
  const EffectParamInfo({
    required this.key,
    required this.label,
    required this.min,
    required this.max,
    required this.defaultValue,
  });

  final String key;
  final String label;
  final int min;
  final int max;
  final int defaultValue;

  /// Returns null for an entry without a usable `key`.
  static EffectParamInfo? tryParse(Object? json) {
    if (json is! Map) return null;
    final key = json['key'];
    if (key is! String || key.isEmpty) return null;
    final min = _asInt(json['min'], 0);
    final max = _asInt(json['max'], 255);
    return EffectParamInfo(
      key: key,
      label: _asString(json['label'], key),
      min: min,
      max: max < min ? min : max,
      defaultValue: _asInt(json['default'], min),
    );
  }
}

/// A built-in effect descriptor from `info.strip_effects` / `info.dmx_effects`
/// (§6.5). [value] is the DMX effect-select value; [id] keys `dmx[].effects`.
class EffectInfo {
  const EffectInfo({
    required this.value,
    required this.id,
    required this.name,
    this.params = const [],
  });

  final int value;
  final String id;
  final String name;
  final List<EffectParamInfo> params;

  /// Returns null for an entry missing `value` or `id`.
  static EffectInfo? tryParse(Object? json) {
    if (json is! Map) return null;
    final value = json['value'];
    final id = json['id'];
    if (value is! int || id is! String || id.isEmpty) return null;
    final rawParams = json['params'];
    return EffectInfo(
      value: value,
      id: id,
      name: _asString(json['name'], id),
      params: rawParams is List
          ? rawParams
              .map(EffectParamInfo.tryParse)
              .whereType<EffectParamInfo>()
              .toList()
          : const [],
    );
  }
}

List<EffectInfo>? _effectList(Object? v) => v is List
    ? v.map(EffectInfo.tryParse).whereType<EffectInfo>().toList()
    : null;

int? _optInt(Object? v) => v is int ? v : null;

String _normColorOrder(Object? v) {
  final u = v is String ? v.toUpperCase() : '';
  return kColorOrders.contains(u) ? u : 'GRB';
}

/// Integer values only (others ignored, §6.3); empty effect objects dropped.
EffectOverrides _parseEffects(Object? v) {
  if (v is! Map) return const {};
  final out = <String, Map<String, int>>{};
  v.forEach((id, params) {
    if (id is! String || params is! Map) return;
    final m = <String, int>{};
    params.forEach((k, val) {
      if (k is String && val is int) m[k] = val;
    });
    if (m.isNotEmpty) out[id] = m;
  });
  return out;
}

/// Sorted copy so serialization (and dirty/adjusted comparisons) doesn't
/// depend on edit order.
Map<String, dynamic> _effectsToJson(EffectOverrides fx) {
  final ids = fx.keys.toList()..sort();
  return {
    for (final id in ids)
      id: {
        for (final k in (fx[id]!.keys.toList()..sort())) k: fx[id]![k],
      },
  };
}

/// One `dmx[]` entry (§6.3).
class DmxDevice {
  const DmxDevice({
    this.channel = 0,
    this.type = DmxType.disabled,
    this.pin = 2,
    this.level = 'LOW',
    this.threshold = 127,
    this.pulse = 10,
    this.multiplier = 1,
    this.blackout = true,
    this.length = 60,
    this.colorOrder = 'GRB',
    this.effects = const {},
  });

  final int channel; // start DMX channel (DMX_EFFECT: input); UI range 1..512
  final DmxType type;
  final int pin;
  final String level; // 'HIGH' or 'LOW'
  final int threshold; // 0..255
  final int pulse;
  final int multiplier;
  final bool blackout;
  final int length; // STRIP LED count, 1..300
  final String colorOrder; // STRIP, one of kColorOrders
  final EffectOverrides effects; // STRIP / DMX_EFFECT

  /// Defaults for a freshly added device (§7.3).
  static const DmxDevice freshDefault = DmxDevice(
    channel: 1,
    type: DmxType.binary,
    pin: 2,
    level: 'HIGH',
    threshold: 127,
    pulse: 10,
    multiplier: 1,
    blackout: true,
  );

  factory DmxDevice.fromJson(Map<String, dynamic> json) => DmxDevice(
        channel: _asInt(json['channel'], 0),
        type: DmxType.fromWire(json['type']),
        pin: _asInt(json['pin'], 2),
        level: _normLevel(json['level']),
        threshold: _asInt(json['threshold'], 127),
        pulse: _asInt(json['pulse'], 10),
        multiplier: _asInt(json['multiplier'], 1),
        blackout: _asBool(json['blackout'], true),
        length: _asInt(json['length'], 60).clamp(1, 300),
        colorOrder: _normColorOrder(json['colorOrder']),
        effects: _parseEffects(json['effects']),
      );

  /// Serializes every field; the device stores/round-trips unused ones (§6.3).
  /// `length`/`colorOrder` are always sent (pre-2.1 firmware ignores them);
  /// `effects` only when non-empty, as the firmware does.
  Map<String, dynamic> toJson() => {
        'channel': channel,
        'type': type.wire,
        'pin': pin,
        'level': level,
        'threshold': threshold,
        'pulse': pulse,
        'multiplier': multiplier,
        'blackout': blackout,
        'length': length,
        'colorOrder': colorOrder,
        if (effects.isNotEmpty) 'effects': _effectsToJson(effects),
      };

  DmxDevice copyWith({
    int? channel,
    DmxType? type,
    int? pin,
    String? level,
    int? threshold,
    int? pulse,
    int? multiplier,
    bool? blackout,
    int? length,
    String? colorOrder,
    EffectOverrides? effects,
  }) =>
      DmxDevice(
        channel: channel ?? this.channel,
        type: type ?? this.type,
        pin: pin ?? this.pin,
        level: level ?? this.level,
        threshold: threshold ?? this.threshold,
        pulse: pulse ?? this.pulse,
        multiplier: multiplier ?? this.multiplier,
        blackout: blackout ?? this.blackout,
        length: length ?? this.length,
        colorOrder: colorOrder ?? this.colorOrder,
        effects: effects ?? this.effects,
      );

  // Any value other than (case-insensitive) "high" reads as LOW (§6.3).
  static String _normLevel(Object? v) =>
      (v is String && v.toLowerCase() == 'high') ? 'HIGH' : 'LOW';
}

/// The `hw` object (§6.2). Pin/freq board defaults only matter when a key is
/// missing; in practice these are always read from the device first.
class HardwareConfig {
  const HardwareConfig({
    this.freq = 600,
    this.ledPin = 2,
    this.buttonPin = 0,
    this.longPressDelay = 5000,
    this.wifiPowerSave = false,
    this.authEnabled = false,
    this.authUser = '',
    this.authPass = '',
  });

  final int freq;
  final int ledPin;
  final int buttonPin;
  final int longPressDelay;
  final bool wifiPowerSave;
  final bool authEnabled;
  final String authUser;
  final String authPass;

  factory HardwareConfig.fromJson(Map<String, dynamic> json) => HardwareConfig(
        freq: _asInt(json['freq'], 600),
        ledPin: _asInt(json['ledPin'], 2),
        buttonPin: _asInt(json['buttonPin'], 0),
        longPressDelay: _asInt(json['longPressDelay'], 5000),
        wifiPowerSave: _asBool(json['wifiPowerSave'], false),
        authEnabled: _asBool(json['authEnabled'], false),
        authUser: _asString(json['authUser'], ''),
        authPass: _asString(json['authPass'], ''),
      );

  Map<String, dynamic> toJson() => {
        'freq': freq,
        'ledPin': ledPin,
        'buttonPin': buttonPin,
        'longPressDelay': longPressDelay,
        'wifiPowerSave': wifiPowerSave,
        'authEnabled': authEnabled,
        'authUser': authUser,
        'authPass': authPass,
      };

  HardwareConfig copyWith({
    int? freq,
    int? ledPin,
    int? buttonPin,
    int? longPressDelay,
    bool? wifiPowerSave,
    bool? authEnabled,
    String? authUser,
    String? authPass,
  }) =>
      HardwareConfig(
        freq: freq ?? this.freq,
        ledPin: ledPin ?? this.ledPin,
        buttonPin: buttonPin ?? this.buttonPin,
        longPressDelay: longPressDelay ?? this.longPressDelay,
        wifiPowerSave: wifiPowerSave ?? this.wifiPowerSave,
        authEnabled: authEnabled ?? this.authEnabled,
        authUser: authUser ?? this.authUser,
        authPass: authPass ?? this.authPass,
      );
}

/// The output-only `info` object (§6.5).
class DeviceRuntimeInfo {
  const DeviceRuntimeInfo({
    this.id = '',
    this.chip = '',
    this.version = '',
    this.built = '',
    this.maxDmxDevices = 8,
    this.ssid = '',
    this.rssi = 0,
    this.uptime = 0,
    this.freeHeap = 0,
    this.ota = false,
    this.droppedWrites,
    this.stripEffects,
    this.stripPins,
    this.maxStrips,
    this.dmxEffects,
    this.presetChannels,
    this.presetActive,
  });

  final String id;
  final String chip;
  final String version;
  final String built;
  final int maxDmxDevices;
  final String ssid;
  final int rssi;
  final int uptime; // ms since boot
  final int freeHeap; // bytes
  final bool ota;
  /// `dmx_dropped_writes` (contract 2.0 §5): DMX-port writes dropped on
  /// internal lock timeout since boot. `null` = not reported (1.x firmware or
  /// a board without a DMX port) — distinct from 0.
  final int? droppedWrites;

  // ---- All optional; null = not reported by this firmware/board. ----
  /// `strip_effects` (2.1.0): STRIP effect catalogue; presence enables STRIP.
  final List<EffectInfo>? stripEffects;
  /// `strip_pins` (2.1.0): allowed STRIP GPIOs where restricted (ESP8266).
  final List<int>? stripPins;
  /// `max_strips` (2.1.0).
  final int? maxStrips;
  /// `dmx_effects` (2.2.0): DMX_EFFECT catalogue; presence enables DMX_EFFECT.
  final List<EffectInfo>? dmxEffects;
  /// `preset_channels` (2.3.0): channels in the default DMX preset.
  final int? presetChannels;
  /// `preset_active` (2.3.0): the preset is driving the devices right now.
  final bool? presetActive;

  factory DeviceRuntimeInfo.fromJson(Map<String, dynamic> json) =>
      DeviceRuntimeInfo(
        id: _asString(json['id'], ''),
        chip: _asString(json['chip'], ''),
        version: _asString(json['version'], ''),
        built: _asString(json['built'], ''),
        maxDmxDevices: _asInt(json['max_dmx_devices'], 8),
        ssid: _asString(json['ssid'], ''),
        rssi: _asInt(json['rssi'], 0),
        uptime: _asInt(json['uptime'], 0),
        freeHeap: _asInt(json['free_heap'], 0),
        ota: _asBool(json['ota'], false),
        droppedWrites: json['dmx_dropped_writes'] is num
            ? (json['dmx_dropped_writes'] as num).toInt()
            : null,
        stripEffects: _effectList(json['strip_effects']),
        stripPins: json['strip_pins'] is List
            ? (json['strip_pins'] as List).whereType<int>().toList()
            : null,
        maxStrips: _optInt(json['max_strips']),
        dmxEffects: _effectList(json['dmx_effects']),
        presetChannels: _optInt(json['preset_channels']),
        presetActive:
            json['preset_active'] is bool ? json['preset_active'] as bool : null,
      );
}

/// The full `GET /config` envelope (§6.1). `info`, `needReboot` and
/// `configVersion` are output-only; only [generalPayload]/[devicesPayload]/
/// [hwPayload] are ever sent back (partial, section-scoped — §5.4).
class DeviceFullConfig {
  const DeviceFullConfig({
    this.configVersion = 1,
    this.needReboot = false,
    this.host = '',
    this.universe = 0,
    this.hw = const HardwareConfig(),
    this.dmx = const [],
    this.info = const DeviceRuntimeInfo(),
  });

  final int configVersion;
  final bool needReboot;
  final String host;
  final int universe;
  final HardwareConfig hw;
  final List<DmxDevice> dmx;
  final DeviceRuntimeInfo info;

  factory DeviceFullConfig.fromJson(Map<String, dynamic> json) {
    final rawDmx = json['dmx'];
    return DeviceFullConfig(
      configVersion: _asInt(json['configVersion'], 1),
      needReboot: _asBool(json['_needReboot'], false),
      host: _asString(json['host'], ''),
      universe: _asInt(json['universe'], 0),
      hw: HardwareConfig.fromJson(
          (json['hw'] as Map?)?.cast<String, dynamic>() ?? const {}),
      dmx: rawDmx is List
          ? rawDmx
              .whereType<Map>()
              .map((e) => DmxDevice.fromJson(e.cast<String, dynamic>()))
              .toList()
          : const [],
      info: DeviceRuntimeInfo.fromJson(
          (json['info'] as Map?)?.cast<String, dynamic>() ?? const {}),
    );
  }

  /// `{host, universe}` — the General section save payload (§7.3).
  Map<String, dynamic> generalPayload() => {'host': host, 'universe': universe};

  /// `{dmx: [...]}` — the Devices section save payload; whole array (§5.4).
  Map<String, dynamic> devicesPayload() =>
      {'dmx': dmx.map((d) => d.toJson()).toList()};

  /// `{hw: {...}}` — the System/Advanced section save payload (§7.3).
  Map<String, dynamic> hwPayload() => {'hw': hw.toJson()};

  DeviceFullConfig copyWith({
    int? configVersion,
    bool? needReboot,
    String? host,
    int? universe,
    HardwareConfig? hw,
    List<DmxDevice>? dmx,
    DeviceRuntimeInfo? info,
  }) =>
      DeviceFullConfig(
        configVersion: configVersion ?? this.configVersion,
        needReboot: needReboot ?? this.needReboot,
        host: host ?? this.host,
        universe: universe ?? this.universe,
        hw: hw ?? this.hw,
        dmx: dmx ?? this.dmx,
        info: info ?? this.info,
      );
}

/// Identifies an editable config section (drives per-section dirty + save).
enum ConfigSection { general, devices, system }
