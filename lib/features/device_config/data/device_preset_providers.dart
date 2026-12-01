import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/dmx_preset.dart';
import 'device_config_client.dart';
import 'device_config_providers.dart';

/// State of the default-DMX-preset editor (contract 2.3.0 §5.6, §7.3 Preset).
/// Independent of the config `draft`: it has its own endpoint and no reboot.
class DevicePresetState {
  const DevicePresetState({
    this.loaded = false,
    this.loading = false,
    this.loadError = '',
    this.saved = const {},
    this.rows = const [],
    this.busy = false,
  });

  /// A `GET /preset` has succeeded at least once.
  final bool loaded;
  final bool loading;

  /// Last load failure ('' = none). Pre-2.3 firmware answers 404 here.
  final String loadError;

  /// The device's preset as last read back.
  final Map<int, int> saved;

  /// The editable rows.
  final List<PresetRow> rows;
  final bool busy;

  PresetValidation get validation => validatePresetRows(rows);

  /// Unsaved edits (an invalid row always counts as dirty).
  bool get dirty {
    final p = validation.preset;
    if (p == null) return true;
    return !_samePreset(p, saved);
  }

  static bool _samePreset(Map<int, int> a, Map<int, int> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  DevicePresetState copyWith({
    bool? loaded,
    bool? loading,
    String? loadError,
    Map<int, int>? saved,
    List<PresetRow>? rows,
    bool? busy,
  }) =>
      DevicePresetState(
        loaded: loaded ?? this.loaded,
        loading: loading ?? this.loading,
        loadError: loadError ?? this.loadError,
        saved: saved ?? this.saved,
        rows: rows ?? this.rows,
        busy: busy ?? this.busy,
      );
}

/// Loads, edits and saves one device's default DMX preset. Nothing is fetched
/// until [ensureLoaded] (the Preset tab opening), so pre-2.3 devices see no
/// extra requests unless the user opens the tab. Mutating calls and toasts go
/// through the device's [DeviceConfigController] so credentials, the 401
/// prompt and messages are shared with the rest of the config screen.
class DevicePresetController extends Notifier<DevicePresetState> {
  DevicePresetController(this.target);

  final DeviceTarget target;

  DeviceConfigClient get _client => ref.read(deviceConfigClientProvider);
  DeviceConfigController get _config =>
      ref.read(deviceConfigControllerProvider(target).notifier);
  DeviceCredentials? get _creds =>
      ref.read(deviceConfigControllerProvider(target)).creds;

  @override
  DevicePresetState build() => const DevicePresetState();

  /// Loads once; later calls are no-ops unless the last load failed.
  Future<void> ensureLoaded() async {
    if (state.loaded || state.loading) return;
    await load();
  }

  Future<void> load() async {
    state = state.copyWith(loading: true, loadError: '');
    try {
      final p =
          await _client.getPreset(target.host, target.port, creds: _creds);
      state = state.copyWith(
          loaded: true, loading: false, saved: p, rows: rowsFromPreset(p));
    } catch (e) {
      state = state.copyWith(loading: false, loadError: e.toString());
    }
  }

  // ---- editing ----
  void setRow(int index, {String? channel, String? value}) {
    if (index < 0 || index >= state.rows.length) return;
    final rows = [...state.rows];
    rows[index] = rows[index].copyWith(channel: channel, value: value);
    state = state.copyWith(rows: rows);
  }

  void removeRow(int index) {
    if (index < 0 || index >= state.rows.length) return;
    state = state.copyWith(rows: [...state.rows]..removeAt(index));
  }

  void addRow() {
    if (state.rows.length >= 512) return;
    state = state.copyWith(rows: [
      ...state.rows,
      PresetRow('${nextPresetChannel(state.rows)}', '0'),
    ]);
  }

  // ---- device calls ----

  /// `POST /preset` with all rows; no-op while rows are invalid.
  Future<void> save() async {
    final p = state.validation.preset;
    if (p == null) return;
    await _store(p, 'Preset saved');
  }

  /// `POST /preset {}` (the UI confirms first).
  Future<void> clear() => _store(const {}, 'Preset cleared');

  Future<void> _store(Map<int, int> preset, String okMessage) async {
    if (state.busy) return;
    state = state.copyWith(busy: true);
    try {
      final fresh = await _config.runAuthenticated((creds) =>
          _client.savePreset(target.host, target.port, preset, creds: creds));
      state = state.copyWith(
          busy: false, saved: fresh, rows: rowsFromPreset(fresh));
      _config.showToast(okMessage);
    } on DeviceAuthException {
      state = state.copyWith(busy: false); // prompt shown by the config ctrl
    } catch (e) {
      state = state.copyWith(busy: false);
      _config.showToast(e.toString());
    }
  }

  /// `GET /dmx-input` → replaces the rows with the last frame's non-zero
  /// channels. Doesn't save.
  Future<void> capture() async {
    if (state.busy) return;
    state = state.copyWith(busy: true);
    try {
      final input =
          await _client.getDmxInput(target.host, target.port, creds: _creds);
      if (!input.received) {
        state = state.copyWith(busy: false);
        _config.showToast(
            'No Art-Net received since boot — nothing to capture');
        return;
      }
      final n = input.values.length;
      state = state.copyWith(busy: false, rows: rowsFromPreset(input.values));
      _config.showToast(
          'Captured $n non-zero channel${n == 1 ? '' : 's'} — review, then Save');
    } catch (e) {
      state = state.copyWith(busy: false);
      _config.showToast('Capture failed: $e');
    }
  }
}

final devicePresetControllerProvider = NotifierProvider.autoDispose
    .family<DevicePresetController, DevicePresetState, DeviceTarget>(
  DevicePresetController.new,
);
