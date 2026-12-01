import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/device_config_providers.dart';
import '../data/device_credentials_store.dart';
import '../data/device_preset_providers.dart';
import '../domain/device_config_model.dart';
import '../domain/device_rules.dart';
import '../domain/gpio_rules.dart';

/// Opens the full-screen device-configuration modal for [host]:[port].
Future<void> showDeviceConfigScreen(
  BuildContext context, {
  required String host,
  required int port,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => DeviceConfigScreen(target: (host: host, port: port)),
    ),
  );
}

/// Mirrors the firmware config SPA (`docs/API_UX_DESIGN.md` §7): a 4-tab editor
/// (General · Devices · Preset · System) over the device REST API. WiFi is out of scope
/// per the contract. See docs/DEVICE_CONFIG_PARITY.md.
class DeviceConfigScreen extends ConsumerWidget {
  const DeviceConfigScreen({super.key, required this.target});

  final DeviceTarget target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = deviceConfigControllerProvider(target);
    final state = ref.watch(provider);

    // Surface controller toasts once each.
    ref.listen(provider.select((s) => s.toastSeq), (_, _) {
      final msg = ref.read(provider).toastMessage;
      if (msg.isEmpty) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg)));
    });

    final title = state.draft?.host.isNotEmpty == true
        ? state.draft!.host
        : 'Configure device';

    Widget body;
    if (state.loading) {
      body = const Center(child: Text('Loading…'));
    } else if (!state.hasData) {
      body = _LoadError(
        message: state.loadError ?? 'Unknown error',
        onRetry: () => ref.read(provider.notifier).load(),
      );
    } else {
      body = _Loaded(target: target);
    }

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(child: body),
    );
  }
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              "Couldn't load configuration:\n$message",
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Loaded extends ConsumerWidget {
  const _Loaded({required this.target});
  final DeviceTarget target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = deviceConfigControllerProvider(target);
    final state = ref.watch(provider);
    final ctrl = ref.read(provider.notifier);
    final draft = state.draft!;
    final info = draft.info;
    // Keep the preset editor alive across tab switches so unsaved rows survive
    // (§7.3); it is disposed with this screen.
    ref.watch(devicePresetControllerProvider(target).select((_) => 0));

    return DefaultTabController(
      length: 4,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (state.needReboot)
            _RebootBanner(busy: state.busy, onReboot: ctrl.reboot),
          if (state.needsAuth) _AuthBanner(target: target),
          _Header(host: draft.host, info: info),
          TabBar(
            tabs: [
              _DirtyTab('General', state.isDirty(ConfigSection.general)),
              _DirtyTab('Devices', state.isDirty(ConfigSection.devices)),
              // Preset edits are not tracked by the tab dot (§7.1).
              const _DirtyTab('Preset', false),
              _DirtyTab('System', state.isDirty(ConfigSection.system)),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                _GeneralSection(target: target),
                _DevicesSection(target: target),
                _PresetSection(target: target),
                _SystemSection(target: target),
              ],
            ),
          ),
          _Footer(info: info),
        ],
      ),
    );
  }
}

class _DirtyTab extends StatelessWidget {
  const _DirtyTab(this.label, this.dirty);
  final String label;
  final bool dirty;

  @override
  Widget build(BuildContext context) {
    return Tab(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label),
          if (dirty) ...[
            const SizedBox(width: 6),
            Icon(
              Icons.circle,
              size: 8,
              color: Theme.of(context).colorScheme.primary,
            ),
          ],
        ],
      ),
    );
  }
}

class _RebootBanner extends StatelessWidget {
  const _RebootBanner({required this.busy, required this.onReboot});
  final bool busy;
  final VoidCallback onReboot;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Changes need a reboot to take effect.',
                style: TextStyle(color: scheme.onTertiaryContainer),
              ),
            ),
            TextButton(
              onPressed: busy ? null : onReboot,
              child: const Text('Reboot now'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Inline credentials prompt shown after a 401 (§5.2).
class _AuthBanner extends ConsumerStatefulWidget {
  const _AuthBanner({required this.target});
  final DeviceTarget target;
  @override
  ConsumerState<_AuthBanner> createState() => _AuthBannerState();
}

class _AuthBannerState extends ConsumerState<_AuthBanner> {
  late final TextEditingController _user;
  late final TextEditingController _pass;

  @override
  void initState() {
    super.initState();
    // Seed with the app-wide default so the user only tweaks what's wrong
    // (usually the password) instead of retyping both.
    final d = ref.read(deviceCredentialStoreProvider).defaultCredentials;
    _user = TextEditingController(text: d?.user ?? '');
    _pass = TextEditingController(text: d?.pass ?? '');
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  void _submit() => ref
      .read(deviceConfigControllerProvider(widget.target).notifier)
      .setCredentials(_user.text, _pass.text);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasDefault =
        ref.read(deviceCredentialStoreProvider).defaultCredentials != null;
    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              hasDefault
                  ? 'The default credentials were rejected. Enter this '
                      'device\'s username and password.'
                  : 'This device requires HTTP authentication.',
              style: TextStyle(color: scheme.onErrorContainer),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _user,
                    decoration: const InputDecoration(
                      labelText: 'Username',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _pass,
                    obscureText: true,
                    onSubmitted: (_) => _submit(),
                    decoration: const InputDecoration(
                      labelText: 'Password',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _submit,
                  child: const Text('Use'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.host, required this.info});
  final String host;
  final DeviceRuntimeInfo info;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final parts = <String>[
      'Up ${_uptime(info.uptime)}',
      '${(info.freeHeap / 1024).round()} KB free',
      if (info.rssi != 0) '${info.rssi} dBm',
      // Contract 2.0 §5: only shown when the device reports the counter.
      if (info.droppedWrites != null) 'DMX drops: ${info.droppedWrites}',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: scheme.primaryContainer,
            child: Icon(Icons.lightbulb, color: scheme.onPrimaryContainer),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ArtNet Node',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                Text(
                  host.isEmpty ? '—' : '$host.local',
                  style: TextStyle(color: scheme.primary),
                ),
                Text(
                  parts.join(' · '),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _uptime(int ms) {
    final s = ms ~/ 1000;
    final d = s ~/ 86400, h = (s % 86400) ~/ 3600, m = (s % 3600) ~/ 60;
    if (d > 0) return '${d}d ${h}h';
    if (h > 0) return '${h}h ${m}m';
    if (m > 0) return '${m}m ${s % 60}s';
    return '${s}s';
  }
}

class _Footer extends StatelessWidget {
  const _Footer({required this.info});
  final DeviceRuntimeInfo info;

  @override
  Widget build(BuildContext context) {
    Widget tile(String value, String label) => Expanded(
      child: Column(
        children: [
          Text(
            value.isEmpty ? '—' : value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          tile('${info.id} · ${info.chip}', 'Device'),
          tile(info.ssid, 'Network'),
          tile(info.version, 'Firmware'),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// General
// ---------------------------------------------------------------------------

class _GeneralSection extends ConsumerWidget {
  const _GeneralSection({required this.target});
  final DeviceTarget target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = deviceConfigControllerProvider(target);
    final state = ref.watch(provider);
    final ctrl = ref.read(provider.notifier);
    final d = state.draft!;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _StrField(
          label: 'Hostname',
          helper: d.host.isEmpty
              ? 'Give the device a name'
              : 'Reachable as ${d.host}.local',
          value: d.host,
          maxLength: 31,
          onChanged: ctrl.setHost,
        ),
        const SizedBox(height: 16),
        _IntField(
          label: 'Art-Net universe',
          helper: 'The universe this node listens on (≥ 0).',
          value: d.universe,
          min: 0,
          onChanged: ctrl.setUniverse,
        ),
        const SizedBox(height: 20),
        _SaveButton(
          dirty: state.isDirty(ConfigSection.general),
          busy: state.busy,
          onSave: () => ctrl.saveSection(ConfigSection.general),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Devices
// ---------------------------------------------------------------------------

class _DevicesSection extends ConsumerWidget {
  const _DevicesSection({required this.target});
  final DeviceTarget target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = deviceConfigControllerProvider(target);
    final state = ref.watch(provider);
    final ctrl = ref.read(provider.notifier);
    final d = state.draft!;
    final atMax = d.dmx.length >= d.info.maxDmxDevices;
    final errorStyle = TextStyle(color: Theme.of(context).colorScheme.error);
    final maxStrips = d.info.maxStrips;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Up to ${d.info.maxDmxDevices} device(s). Saving replaces the whole list.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (d.dmx.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'At least one device is required — add one or set a device to '
              'Disabled instead of removing the last.',
              style: errorStyle,
            ),
          ),
        if (stripsOverLimit(d.dmx, d.info))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'This board supports at most $maxStrips STRIP '
              'device${maxStrips == 1 ? '' : 's'}; extra strips will be '
              'disabled by the firmware.',
              style: errorStyle,
            ),
          ),
        if (dmxEffectsBlockedByRepeater(d.dmx))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'A REPEATER owns the DMX output, so the firmware will disable '
              'every DMX effect device. Use one or the other on this board.',
              style: errorStyle,
            ),
          ),
        const SizedBox(height: 8),
        for (var i = 0; i < d.dmx.length; i++)
          _DeviceCard(
            key: ValueKey('dmx-$i'),
            index: i,
            devices: d.dmx,
            info: d.info,
            hw: d.hw,
            onChanged: (dev) => ctrl.setDevice(i, dev),
            onRemove: () => ctrl.removeDevice(i),
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: atMax ? null : ctrl.addDevice,
          icon: const Icon(Icons.add),
          label: Text(atMax ? 'Maximum reached' : 'Add device'),
        ),
        const SizedBox(height: 16),
        _SaveButton(
          label: 'Save devices',
          dirty: state.isDirty(ConfigSection.devices) && d.dmx.isNotEmpty,
          busy: state.busy,
          onSave: () => ctrl.saveSection(ConfigSection.devices),
        ),
      ],
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({
    super.key,
    required this.index,
    required this.devices,
    required this.info,
    required this.hw,
    required this.onChanged,
    required this.onRemove,
  });

  final int index;
  final List<DmxDevice> devices;
  final DeviceRuntimeInfo info;
  final HardwareConfig hw;
  final ValueChanged<DmxDevice> onChanged;
  final VoidCallback onRemove;

  static String _typeLabel(DmxType t) => switch (t) {
        DmxType.binary => 'Relay (BINARY)',
        DmxType.dimmer => 'Dimmer',
        DmxType.servo => 'Servo',
        DmxType.repeater => 'Repeater (DMX out)',
        DmxType.strip => 'LED strip',
        DmxType.dmxEffect => 'DMX effect',
        DmxType.disabled => 'Disabled',
      };

  @override
  Widget build(BuildContext context) {
    final device = devices[index];
    final t = device.type;
    final chip = info.chip;
    final errorStyle = TextStyle(
      color: Theme.of(context).colorScheme.error,
      fontSize: 12,
    );
    final stripPins = info.stripPins;
    final blockStrip = stripLimitHit(devices, info) && t != DmxType.strip;
    final effects =
        t == DmxType.strip ? info.stripEffects : info.dmxEffects;
    final sharedWith = stripPinSharedWith(devices, index);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Device ${index + 1}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: onRemove,
                ),
              ],
            ),
            DropdownButtonFormField<DmxType>(
              initialValue: t,
              decoration: const InputDecoration(
                labelText: 'Type',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                for (final type in availableDmxTypes(info, current: t))
                  DropdownMenuItem(
                    value: type,
                    // §7.3: STRIP is disabled on other cards at max_strips.
                    enabled: !(type == DmxType.strip && blockStrip),
                    child: Text(_typeLabel(type)),
                  ),
              ],
              onChanged: (v) => onChanged(
                  v == null ? device : changeDmxType(device, v, info)),
            ),
            const SizedBox(height: 12),
            _IntField(
              label: t == DmxType.dmxEffect
                  ? 'Input channel (1–512)'
                  : 'Start channel (1–512)',
              helper: t == DmxType.dmxEffect
                  ? 'Its value selects the effect; 0 = off.'
                  : null,
              value: device.channel,
              min: 1,
              max: 512,
              onChanged: (v) => onChanged(device.copyWith(channel: v)),
            ),
            if (t.showsPin) ...[
              const SizedBox(height: 12),
              if (t == DmxType.strip && stripPins != null && stripPins.isNotEmpty)
                DropdownButtonFormField<int>(
                  key: ValueKey('strip-pin-$index-${device.pin}'),
                  initialValue: device.pin,
                  decoration: const InputDecoration(
                    labelText: 'GPIO pin',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final p in {...stripPins, device.pin})
                      DropdownMenuItem(value: p, child: Text('$p')),
                  ],
                  onChanged: (v) =>
                      onChanged(device.copyWith(pin: v ?? device.pin)),
                )
              else
                _IntField(
                  label: 'GPIO pin',
                  value: device.pin,
                  min: 0,
                  onChanged: (v) => onChanged(device.copyWith(pin: v)),
                ),
              // Contract 2.0 §3: the firmware forces entries with an invalid
              // pin to DISABLED without an error — warn before saving.
              if (!isValidGpioPin(chip, device.pin))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'GPIO ${device.pin} is not usable on $chip — the device '
                    'will disable this entry on save.',
                    style: errorStyle,
                  ),
                ),
              // Contract 2.1 STRIP rules (3) and (4).
              if (stripPinIsReserved(device, hw))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'GPIO ${device.pin} is the status LED or button pin; the '
                    'firmware will disable this strip. Pick another pin.',
                    style: errorStyle,
                  ),
                ),
              if (sharedWith != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'GPIO ${device.pin} is also used by Device '
                    '${sharedWith + 1}; the firmware may disable this strip.',
                    style: errorStyle,
                  ),
                ),
            ],
            if (t.showsStripFields) ...[
              const SizedBox(height: 12),
              _IntField(
                label: 'LED count (1–300)',
                value: device.length,
                min: 1,
                max: 300,
                onChanged: (v) => onChanged(device.copyWith(length: v)),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: device.colorOrder,
                decoration: const InputDecoration(
                  labelText: 'Colour order',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final o in kColorOrders)
                    DropdownMenuItem(value: o, child: Text(o)),
                ],
                onChanged: (v) => onChanged(
                    device.copyWith(colorOrder: v ?? device.colorOrder)),
              ),
            ],
            if (t.showsLevel) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: device.level,
                decoration: const InputDecoration(
                  labelText: 'Active level',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 'HIGH', child: Text('HIGH')),
                  DropdownMenuItem(value: 'LOW', child: Text('LOW')),
                ],
                onChanged: (v) =>
                    onChanged(device.copyWith(level: v ?? device.level)),
              ),
            ],
            if (t.showsThreshold) ...[
              const SizedBox(height: 12),
              _IntField(
                label: 'On/off threshold (0–255)',
                value: device.threshold,
                min: 0,
                max: 255,
                onChanged: (v) => onChanged(device.copyWith(threshold: v)),
              ),
            ],
            if (t.showsPulse) ...[
              const SizedBox(height: 12),
              _IntField(
                label: 'Strobe pulse',
                value: device.pulse,
                min: 0,
                onChanged: (v) => onChanged(device.copyWith(pulse: v)),
              ),
            ],
            if (t.showsMultiplier) ...[
              const SizedBox(height: 12),
              _IntField(
                label: 'Strobe multiplier',
                value: device.multiplier,
                min: 1,
                onChanged: (v) => onChanged(device.copyWith(multiplier: v)),
              ),
            ],
            if (t.showsBlackout)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Blackout on DMX signal loss'),
                value: device.blackout,
                onChanged: (v) =>
                    onChanged(device.copyWith(blackout: v ?? device.blackout)),
              ),
            if (t.showsEffects && effects != null)
              _EffectSettings(
                effects: effects,
                value: device.effects,
                onChanged: (fx) => onChanged(device.copyWith(effects: fx)),
              ),
          ],
        ),
      ),
    );
  }
}

/// Collapsible per-effect parameter overrides for STRIP / DMX_EFFECT (§7.3),
/// rendered from the device's discovered catalogue. Only non-default values are
/// kept (see [setEffectParam]).
class _EffectSettings extends StatelessWidget {
  const _EffectSettings({
    required this.effects,
    required this.value,
    required this.onChanged,
  });

  final List<EffectInfo> effects;
  final EffectOverrides value;
  final ValueChanged<EffectOverrides> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      title: const Text('Effect settings'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final fx in effects) ...[
          const SizedBox(height: 8),
          Text('${fx.name} — DMX value ${fx.value}',
              style: theme.textTheme.titleSmall),
          if (fx.params.isEmpty)
            Text('No settings.', style: theme.textTheme.bodySmall),
          for (final p in fx.params) ...[
            const SizedBox(height: 8),
            _OptIntField(
              label: p.label,
              hint: '${p.defaultValue}',
              helper: '${p.min}–${p.max}, default ${p.defaultValue}',
              value: value[fx.id]?[p.key],
              onChanged: (v) => onChanged(setEffectParam(value, fx, p, v)),
            ),
          ],
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Preset (contract 2.3.0 §5.6)
// ---------------------------------------------------------------------------

class _PresetSection extends ConsumerStatefulWidget {
  const _PresetSection({required this.target});
  final DeviceTarget target;

  @override
  ConsumerState<_PresetSection> createState() => _PresetSectionState();
}

class _PresetSectionState extends ConsumerState<_PresetSection> {
  @override
  void initState() {
    super.initState();
    // Fetch on first open only; pre-2.3 devices see no traffic otherwise.
    Future.microtask(() => ref
        .read(devicePresetControllerProvider(widget.target).notifier)
        .ensureLoaded());
  }

  @override
  Widget build(BuildContext context) {
    final provider = devicePresetControllerProvider(widget.target);
    final st = ref.watch(provider);
    final ctrl = ref.read(provider.notifier);
    final info = ref.watch(deviceConfigControllerProvider(widget.target)
        .select((s) => s.draft?.info));
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (!st.loaded) {
      if (st.loadError.isEmpty) {
        return const Center(child: Text('Loading…'));
      }
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            "Couldn't load the preset: ${st.loadError}. This firmware may not "
            'support presets.',
            style: TextStyle(color: scheme.error),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: st.loading ? null : ctrl.load,
            icon: const Icon(Icons.refresh),
            label: const Text('Retry'),
          ),
        ],
      );
    }

    final error = st.validation.error;
    final dirty = st.dirty;
    final String status;
    if (st.saved.isEmpty) {
      status = 'No preset saved — devices black out on DMX silence as usual.';
    } else if (info?.presetActive == true) {
      status = 'Active now: no Art-Net is coming in.';
    } else {
      status = 'Standing by: live Art-Net is in control.';
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'DMX values the devices get, as if a console sent them, whenever no '
          'Art-Net is coming in: from power-on until the first packet (also '
          'while WiFi is down) and after 5 s of silence. Channels not listed '
          'are 0. Devices with blackout turned off keep their last value once '
          'a console has been heard. Applies immediately, no reboot.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Text(status, style: theme.textTheme.titleSmall),
        const SizedBox(height: 12),
        for (var i = 0; i < st.rows.length; i++)
          Padding(
            key: ValueKey('preset-row-$i'),
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: _StrField(
                    label: 'DMX channel',
                    value: st.rows[i].channel,
                    numeric: true,
                    onChanged: (v) => ctrl.setRow(i, channel: v),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _StrField(
                    label: 'Value (0–255)',
                    value: st.rows[i].value,
                    numeric: true,
                    onChanged: (v) => ctrl.setRow(i, value: v),
                  ),
                ),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close),
                  onPressed: st.busy ? null : () => ctrl.removeRow(i),
                ),
              ],
            ),
          ),
        if (st.rows.isEmpty)
          Text('No channels yet.', style: theme.textTheme.bodySmall),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(error, style: TextStyle(color: scheme.error)),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed:
                  st.busy || st.rows.length >= 512 ? null : ctrl.addRow,
              icon: const Icon(Icons.add),
              label: const Text('Add channel'),
            ),
            OutlinedButton.icon(
              onPressed: st.busy ? null : ctrl.capture,
              icon: const Icon(Icons.input),
              label: const Text('Capture current input'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: (dirty && error == null && !st.busy) ? ctrl.save : null,
          child: Text(st.busy ? 'Saving…' : (dirty ? 'Save preset' : 'Saved')),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
          onPressed: st.busy || (st.saved.isEmpty && st.rows.isEmpty)
              ? null
              : () async {
                  if (await _confirm(
                    context,
                    'Clear the default preset?',
                    'Devices will go back to blacking out on DMX silence.',
                    danger: true,
                  )) {
                    ctrl.clear();
                  }
                },
          child: const Text('Clear preset'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// System
// ---------------------------------------------------------------------------

class _SystemSection extends ConsumerWidget {
  const _SystemSection({required this.target});
  final DeviceTarget target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = deviceConfigControllerProvider(target);
    final state = ref.watch(provider);
    final ctrl = ref.read(provider.notifier);
    final d = state.draft!;
    final hw = d.hw;
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (d.info.ota)
          Builder(
            builder: (context) {
              final otaUrl = 'http://${d.host}.local/update';
              return Card(
                child: ListTile(
                  leading: const Icon(Icons.system_update),
                  title: const Text('Firmware updater'),
                  subtitle: Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(text: 'Open '),
                        TextSpan(
                          text: otaUrl,
                          style: TextStyle(
                            color: scheme.primary,
                            decoration: TextDecoration.underline,
                            decorationColor: scheme.primary,
                          ),
                        ),
                        const TextSpan(text: ' in a browser.'),
                      ],
                    ),
                  ),
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () => _openOta(context, Uri.parse(otaUrl)),
                ),
              );
            },
          ),
        ExpansionTile(
          title: const Text('Advanced'),
          childrenPadding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Text(
              'Changing pins, PWM frequency or the button can stop the device '
              'working or lock you out. Only change these if you know your '
              "board's wiring.",
              style: TextStyle(color: scheme.error),
            ),
            const SizedBox(height: 12),
            _IntField(
              label: 'PWM frequency (Hz)',
              value: hw.freq,
              min: 100,
              onChanged: (v) => ctrl.setHardware(hw.copyWith(freq: v)),
            ),
            const SizedBox(height: 12),
            _IntField(
              label: 'Button long-press (ms)',
              helper: 'Holding the button this long resets WiFi.',
              value: hw.longPressDelay,
              min: 500,
              onChanged: (v) =>
                  ctrl.setHardware(hw.copyWith(longPressDelay: v)),
            ),
            const SizedBox(height: 12),
            _IntField(
              label: 'Status LED pin',
              value: hw.ledPin,
              min: 0,
              onChanged: (v) => ctrl.setHardware(hw.copyWith(ledPin: v)),
            ),
            if (!isValidGpioPin(d.info.chip, hw.ledPin))
              Text(
                'GPIO ${hw.ledPin} is not usable on ${d.info.chip} — the '
                'device will keep the previous value.',
                style: TextStyle(color: scheme.error, fontSize: 12),
              ),
            const SizedBox(height: 12),
            _IntField(
              label: 'Button pin',
              value: hw.buttonPin,
              min: 0,
              onChanged: (v) => ctrl.setHardware(hw.copyWith(buttonPin: v)),
            ),
            if (!isValidGpioPin(d.info.chip, hw.buttonPin))
              Text(
                'GPIO ${hw.buttonPin} is not usable on ${d.info.chip} — the '
                'device will keep the previous value.',
                style: TextStyle(color: scheme.error, fontSize: 12),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('WiFi power saving (higher latency)'),
              subtitle: const Text(
                'Off = lowest Art-Net latency; on = lower power.',
              ),
              value: hw.wifiPowerSave,
              onChanged: (v) => ctrl.setHardware(hw.copyWith(wifiPowerSave: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Require HTTP authentication for changes'),
              value: hw.authEnabled,
              onChanged: (v) => ctrl.setHardware(hw.copyWith(authEnabled: v)),
            ),
            if (hw.authEnabled) ...[
              _StrField(
                label: 'Username',
                value: hw.authUser,
                onChanged: (v) => ctrl.setHardware(hw.copyWith(authUser: v)),
              ),
              const SizedBox(height: 12),
              // Contract 2.0 §1: the stored password is write-only; this field
              // is keyed on savedGeneration so it re-mounts after every
              // load/save instead of echoing the fetched model value. A
              // pending user-typed replacement isn't secret (they just typed
              // it), so it's re-seeded on remount — only the fetched password
              // is never shown.
              _PasswordField(
                key: ValueKey('authPass-${state.savedGeneration}'),
                pending: hw.authPass == state.saved!.hw.authPass
                    ? ''
                    : hw.authPass,
                onChanged: ctrl.setAuthPassInput,
              ),
              const SizedBox(height: 4),
              Text(
                'Leave the password blank to keep the current one. To stop '
                'requiring a password, turn the switch above off. The device '
                'asks for these credentials on the next change/reboot/reset.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 16),
            _SaveButton(
              label: 'Save advanced',
              dirty: state.isDirty(ConfigSection.system),
              busy: state.busy,
              onSave: () => ctrl.saveSection(ConfigSection.system),
            ),
          ],
        ),
        const Divider(height: 32),
        Text('Power & WiFi', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: state.busy
              ? null
              : () async {
                  if (await _confirm(
                    context,
                    'Reboot device?',
                    'The device will restart and be briefly unreachable.',
                  )) {
                    ctrl.reboot();
                  }
                },
          icon: const Icon(Icons.restart_alt),
          label: const Text('Reboot'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
          onPressed: state.busy
              ? null
              : () async {
                  if (await _confirm(
                    context,
                    'Reset WiFi?',
                    'The device will forget its WiFi and reboot into its '
                        'setup portal. You will lose access from this app '
                        'until it is reconnected.',
                    danger: true,
                  )) {
                    ctrl.resetWifi();
                  }
                },
          icon: const Icon(Icons.wifi_off),
          label: const Text('Reset WiFi'),
        ),
      ],
    );
  }

  Future<void> _openOta(BuildContext context, Uri uri) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) {
        messenger.showSnackBar(SnackBar(content: Text('Could not open $uri')));
      }
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not open browser: $e')),
      );
    }
  }
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String message, {
  bool danger = false,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: danger
              ? FilledButton.styleFrom(backgroundColor: scheme.error)
              : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Confirm'),
        ),
      ],
    ),
  );
  return ok ?? false;
}

// ---------------------------------------------------------------------------
// Shared form widgets
// ---------------------------------------------------------------------------

class _SaveButton extends StatelessWidget {
  const _SaveButton({
    this.label = 'Save',
    required this.dirty,
    required this.busy,
    required this.onSave,
  });

  final String label;
  final bool dirty;
  final bool busy;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      onPressed: (dirty && !busy) ? onSave : null,
      child: Text(busy ? 'Saving…' : (dirty ? label : 'Saved')),
    );
  }
}

/// Integer field whose controller only re-syncs from the model while unfocused,
/// so reactive rebuilds never fight the cursor.
class _IntField extends StatefulWidget {
  const _IntField({
    required this.label,
    this.helper,
    required this.value,
    this.min,
    this.max,
    required this.onChanged,
  });

  final String label;
  final String? helper;
  final int value;
  final int? min;
  final int? max;
  final ValueChanged<int> onChanged;

  @override
  State<_IntField> createState() => _IntFieldState();
}

class _IntFieldState extends State<_IntField> {
  late final TextEditingController _c = TextEditingController(
    text: '${widget.value}',
  );
  final FocusNode _focus = FocusNode();

  @override
  void didUpdateWidget(covariant _IntField old) {
    super.didUpdateWidget(old);
    final s = '${widget.value}';
    if (!_focus.hasFocus && _c.text != s) _c.text = s;
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      focusNode: _focus,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      onChanged: (t) {
        final n = int.tryParse(t);
        if (n == null) return;
        var v = n;
        if (widget.min != null && v < widget.min!) v = widget.min!;
        if (widget.max != null && v > widget.max!) v = widget.max!;
        widget.onChanged(v);
      },
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.helper,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
    );
  }
}

/// String field with the same focus-aware re-sync behavior as [_IntField].
class _StrField extends StatefulWidget {
  const _StrField({
    required this.label,
    this.helper,
    required this.value,
    this.maxLength,
    this.numeric = false,
    required this.onChanged,
  });

  final String label;
  final String? helper;
  final String value;
  final int? maxLength;
  final bool numeric; // digits-only keyboard + input
  final ValueChanged<String> onChanged;

  @override
  State<_StrField> createState() => _StrFieldState();
}

class _StrFieldState extends State<_StrField> {
  late final TextEditingController _c = TextEditingController(
    text: widget.value,
  );
  final FocusNode _focus = FocusNode();

  @override
  void didUpdateWidget(covariant _StrField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _c.text != widget.value) _c.text = widget.value;
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      focusNode: _focus,
      maxLength: widget.maxLength,
      keyboardType: widget.numeric ? TextInputType.number : null,
      inputFormatters:
          widget.numeric ? [FilteringTextInputFormatter.digitsOnly] : null,
      onChanged: widget.onChanged,
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.helper,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
    );
  }
}

/// Optional integer field: empty means "unset" (null) and shows [hint] as a
/// placeholder. Same focus-aware re-sync as [_IntField]. Values aren't clamped
/// while typing — the firmware clamps effect params to their range at use.
class _OptIntField extends StatefulWidget {
  const _OptIntField({
    required this.label,
    this.hint,
    this.helper,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final String? hint;
  final String? helper;
  final int? value;
  final ValueChanged<int?> onChanged;

  @override
  State<_OptIntField> createState() => _OptIntFieldState();
}

class _OptIntFieldState extends State<_OptIntField> {
  late final TextEditingController _c =
      TextEditingController(text: widget.value?.toString() ?? '');
  final FocusNode _focus = FocusNode();

  @override
  void didUpdateWidget(covariant _OptIntField old) {
    super.didUpdateWidget(old);
    final s = widget.value?.toString() ?? '';
    if (!_focus.hasFocus && _c.text != s) _c.text = s;
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      focusNode: _focus,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      onChanged: (t) => widget.onChanged(int.tryParse(t)),
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: widget.hint,
        helperText: widget.helper,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
    );
  }
}

/// Device auth password input (contract 2.0 §1). Unlike [_StrField] it never
/// displays the fetched model value: the device can't return the real
/// password, so a field with no pending change starts blank ("unchanged").
/// A pending (user-typed, unsaved) replacement is re-shown on remount via
/// [pending] — it isn't secret, the user just typed it. Typing sends a
/// replacement via [onChanged]; erasing back to empty reverts to "keep
/// current". The parent re-keys this widget after each load/save so it
/// starts fresh from [pending].
class _PasswordField extends StatefulWidget {
  const _PasswordField({
    super.key,
    required this.pending,
    required this.onChanged,
  });

  final String pending;
  final ValueChanged<String> onChanged;

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  late final TextEditingController _c = TextEditingController(
    text: widget.pending,
  );

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      obscureText: true,
      autocorrect: false,
      enableSuggestions: false,
      onChanged: widget.onChanged,
      decoration: const InputDecoration(
        labelText: 'Password',
        hintText: 'unchanged',
        helperText: 'Leave blank to keep the current password.',
        border: OutlineInputBorder(),
        isDense: true,
      ),
    );
  }
}
