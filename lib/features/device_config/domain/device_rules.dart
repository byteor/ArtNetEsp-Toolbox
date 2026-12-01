/// Pure Devices-section rules for contract 2.1.0 (STRIP) and 2.2.0
/// (DMX_EFFECT), mirroring the firmware SPA (`API_UX_DESIGN.md` §6.3, §7.3).
/// Advisory only — the firmware validates server-side and silently downgrades
/// offending entries to `DISABLED`; these let the UI warn before saving.
library;

import 'device_config_model.dart';

/// The Type options for a device card. `STRIP`/`DMX_EFFECT` are offered only
/// when the device reports the matching effect catalogue; [current] is always
/// included so a dropdown never lacks its selected value.
List<DmxType> availableDmxTypes(DeviceRuntimeInfo info, {DmxType? current}) {
  bool offered(DmxType t) => switch (t) {
        DmxType.strip => info.stripEffects != null || current == t,
        DmxType.dmxEffect => info.dmxEffects != null || current == t,
        _ => true,
      };
  return DmxType.values.where(offered).toList();
}

/// Changes a device's type. Switching to STRIP selects `strip_pins[0]` when the
/// board restricts strip pins (§7.3).
DmxDevice changeDmxType(DmxDevice d, DmxType type, DeviceRuntimeInfo info) {
  final pins = info.stripPins;
  if (type == DmxType.strip && d.type != DmxType.strip && pins != null &&
      pins.isNotEmpty) {
    return d.copyWith(type: type, pin: pins.first);
  }
  return d.copyWith(type: type);
}

int _stripCount(List<DmxDevice> devices) =>
    devices.where((d) => d.type == DmxType.strip).length;

/// True when no further STRIP may be added (the option is disabled on other
/// cards). Never blocks an existing strip.
bool stripLimitHit(List<DmxDevice> devices, DeviceRuntimeInfo info) {
  final max = info.maxStrips;
  return max != null && _stripCount(devices) >= max;
}

/// True when the list already has more strips than the chip supports.
bool stripsOverLimit(List<DmxDevice> devices, DeviceRuntimeInfo info) {
  final max = info.maxStrips;
  return max != null && _stripCount(devices) > max;
}

/// A REPEATER owns the DMX output, so the firmware disables every DMX_EFFECT.
bool dmxEffectsBlockedByRepeater(List<DmxDevice> devices) =>
    devices.any((d) => d.type == DmxType.repeater) &&
    devices.any((d) => d.type == DmxType.dmxEffect);

/// STRIP rule (3): a strip on the status-LED or button pin is disabled.
bool stripPinIsReserved(DmxDevice d, HardwareConfig hw) =>
    d.type == DmxType.strip && (d.pin == hw.ledPin || d.pin == hw.buttonPin);

/// STRIP rule (4): the index of another enabled pin-driving device that uses
/// the same GPIO as the STRIP at [index], or null. REPEATER, DMX_EFFECT and
/// DISABLED own no pin.
int? stripPinSharedWith(List<DmxDevice> devices, int index) {
  if (index < 0 || index >= devices.length) return null;
  final d = devices[index];
  if (d.type != DmxType.strip) return null;
  for (var i = 0; i < devices.length; i++) {
    if (i == index) continue;
    final o = devices[i];
    if (o.type.showsPin && o.pin == d.pin) return i;
  }
  return null;
}

/// Sets one effect parameter override (§7.3): only values that differ from the
/// parameter's default are kept, empty effect objects are dropped. A null
/// [value] (cleared input) removes the override.
EffectOverrides setEffectParam(
  EffectOverrides current,
  EffectInfo effect,
  EffectParamInfo param,
  int? value,
) {
  final next = <String, Map<String, int>>{
    for (final e in current.entries) e.key: {...e.value},
  };
  final params = next[effect.id] ?? <String, int>{};
  if (value == null || value == param.defaultValue) {
    params.remove(param.key);
  } else {
    params[param.key] = value;
  }
  if (params.isEmpty) {
    next.remove(effect.id);
  } else {
    next[effect.id] = params;
  }
  return next;
}
