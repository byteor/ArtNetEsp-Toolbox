/// Default DMX preset (contract 2.3.0, `API_UX_DESIGN.md` §5.6): a sparse map
/// of DMX channel (1–512) → value (0–255) the device plays whenever no Art-Net
/// is coming in. Wire form is `{"<channel>": <value>}`; in Dart it is a
/// `Map<int, int>` ordered by ascending channel.
///
/// Pure Dart; parsing never trusts device input.
library;

final RegExp _digits = RegExp(r'^\d+$');

/// Canonical channel key: decimal digits, no leading zeros, 1–512.
int? _channelKey(Object? k) {
  if (k is! String || !_digits.hasMatch(k)) return null;
  if (k.length > 1 && k.startsWith('0')) return null;
  final n = int.tryParse(k);
  return (n != null && n >= 1 && n <= 512) ? n : null;
}

Map<int, int> _sorted(Map<int, int> m) {
  final keys = m.keys.toList()..sort();
  return {for (final k in keys) k: m[k]!};
}

/// Parses a `GET /preset` body (or `/dmx-input` `values`), skipping any entry
/// with a bad channel key or a non-integer / out-of-range value.
Map<int, int> parseDmxPreset(Object? json) {
  if (json is! Map) return const {};
  final out = <int, int>{};
  json.forEach((k, v) {
    final ch = _channelKey(k);
    if (ch != null && v is int && v >= 0 && v <= 255) out[ch] = v;
  });
  return _sorted(out);
}

/// The `POST /preset` body.
Map<String, int> dmxPresetToJson(Map<int, int> preset) {
  final s = _sorted(preset);
  return {for (final e in s.entries) '${e.key}': e.value};
}

/// One editable preset row. Kept as raw strings so a half-typed value doesn't
/// jump around while the user edits.
class PresetRow {
  const PresetRow(this.channel, this.value);

  final String channel;
  final String value;

  PresetRow copyWith({String? channel, String? value}) =>
      PresetRow(channel ?? this.channel, value ?? this.value);

  @override
  bool operator ==(Object other) =>
      other is PresetRow && other.channel == channel && other.value == value;

  @override
  int get hashCode => Object.hash(channel, value);

  @override
  String toString() => 'PresetRow($channel, $value)';
}

/// Rows sorted by channel, as shown after a load or capture.
List<PresetRow> rowsFromPreset(Map<int, int> preset) => [
      for (final e in _sorted(preset).entries)
        PresetRow('${e.key}', '${e.value}'),
    ];

/// Result of validating the rows: either a [preset] or the first [error].
class PresetValidation {
  const PresetValidation.ok(Map<int, int> this.preset) : error = null;
  const PresetValidation.fail(String this.error) : preset = null;

  final Map<int, int>? preset;
  final String? error;
}

bool _isInt(String s, int min, int max) {
  final t = s.trim();
  if (!_digits.hasMatch(t)) return false;
  final n = int.parse(t);
  return n >= min && n <= max;
}

/// Client-side validation (range, integers, no duplicate channels) with the
/// SPA's error messages (§7.3).
PresetValidation validatePresetRows(List<PresetRow> rows) {
  final out = <int, int>{};
  for (final r in rows) {
    if (!_isInt(r.channel, 1, 512)) {
      return PresetValidation.fail('Channel "${r.channel}" must be 1-512');
    }
    if (!_isInt(r.value, 0, 255)) {
      return PresetValidation.fail(
          'Value for channel ${r.channel} must be 0-255');
    }
    final ch = int.parse(r.channel.trim());
    if (out.containsKey(ch)) {
      return PresetValidation.fail('Channel $ch is listed twice');
    }
    out[ch] = int.parse(r.value.trim());
  }
  return PresetValidation.ok(_sorted(out));
}

/// The channel for "+ Add channel": one after the highest valid channel listed
/// (capped at 512), or 1.
int nextPresetChannel(List<PresetRow> rows) {
  var max = 0;
  for (final r in rows) {
    final n = int.tryParse(r.channel.trim());
    if (n != null && n >= 1 && n <= 512 && n > max) max = n;
  }
  return max == 0 ? 1 : (max + 1 > 512 ? 512 : max + 1);
}

/// `GET /dmx-input`: the last Art-Net frame on the node's universe (non-zero
/// channels only), used by "Capture current input".
class DmxInput {
  const DmxInput({
    required this.received,
    required this.ageMs,
    required this.values,
  });

  final bool received;
  final int ageMs;
  final Map<int, int> values;

  factory DmxInput.fromJson(Map<String, dynamic> json) => DmxInput(
        received: json['received'] is bool ? json['received'] as bool : false,
        ageMs: json['age_ms'] is int ? json['age_ms'] as int : 0,
        values: parseDmxPreset(json['values']),
      );
}
