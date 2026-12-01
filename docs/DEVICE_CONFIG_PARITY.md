# Device Config UI Parity

How ArtNetApp's **Configure device** screen stays logically identical (layout +
behavior) to the ArtNetEsp firmware's own web config SPA.

## Authoritative source

- **Contract:** - the firmware's "[REST API & UI Design Contract](https://github.com/byteor/ArtNetEsp/blob/main/docs/API_UX_DESIGN.md)". **This document wins on
  conflict** with firmware source or this file.
- **Pinned version:** contract **v2.3.0**. The app remains compatible with
  1.0.0 and 2.0.0 devices — see the migration notes below.
- **Client constant:** `kSupportedContractVersion` in
  [device_config_client.dart](../lib/features/device_config/data/device_config_client.dart).
  Keep it equal to the contract version this app targets.

> **WiFi is intentionally out of scope.** The v1.0.0 contract envelope has no
> `wifi` key and the SPA has only three tabs (General · Devices · System); WiFi
> is configured via the device's captive portal + `POST /reset-wifi`.

## Flutter implementation map

| Concern                                                 | File                                                                                                           |
| ------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| Schema model (envelope, `hw`, `dmx`, `DmxType`, `info`) | [domain/device_config_model.dart](../lib/features/device_config/domain/device_config_model.dart)               |
| REST client (GET/POST, 202→re-GET, auth, errors)        | [data/device_config_client.dart](../lib/features/device_config/data/device_config_client.dart)                 |
| State/draft/dirty/save controller                       | [data/device_config_providers.dart](../lib/features/device_config/data/device_config_providers.dart)           |
| STRIP / DMX_EFFECT rules (type options, limits, pins, effect overrides) | [domain/device_rules.dart](../lib/features/device_config/domain/device_rules.dart) |
| Default DMX preset codec + row validation               | [domain/dmx_preset.dart](../lib/features/device_config/domain/dmx_preset.dart)                                 |
| Preset editor controller                                | [data/device_preset_providers.dart](../lib/features/device_config/data/device_preset_providers.dart)           |
| Auth: default creds + per-host cache                    | [data/device_credentials_store.dart](../lib/features/device_config/data/device_credentials_store.dart)         |
| Full-screen modal UI (tabs + sections)                  | [presentation/device_config_screen.dart](../lib/features/device_config/presentation/device_config_screen.dart) |
| Entry point (Configure button on active devices)        | [scan_screen.dart](../lib/features/scan/presentation/scan_screen.dart) `_DeviceTile`                           |

## Section / field parity (contract §7.3)

**General** → saves `{host, universe}`

| Contract control                 | JSON key   | Flutter widget             |
| -------------------------------- | ---------- | -------------------------- |
| Hostname (text, maxlen 31)       | `host`     | `_StrField` (maxLength 31) |
| Art-Net universe (number, min 0) | `universe` | `_IntField` (min 0)        |

**Devices** → saves `{dmx: [all cards]}` (whole array; empty = no-op → disable via `DISABLED`)

| Contract control         | JSON key     | Shown for                     | Flutter                                     |
| ------------------------ | ------------ | ----------------------------- | ------------------------------------------- |
| Type (select)            | `type`       | always                        | `DropdownButtonFormField<DmxType>`, options from `availableDmxTypes` |
| Start channel (1–512)    | `channel`    | always (DMX_EFFECT: "Input channel") | `_IntField` (1–512)                  |
| GPIO pin (≥0)            | `pin`        | BINARY, DIMMER, SERVO, STRIP  | `_IntField`, gated by `DmxType.showsPin`; STRIP with `info.strip_pins` → dropdown |
| Active level (HIGH/LOW)  | `level`      | BINARY, DIMMER                | dropdown, `DmxType.showsLevel`              |
| On/off threshold (0–255) | `threshold`  | BINARY                        | `_IntField`, `DmxType.showsThreshold`       |
| Strobe pulse (≥0)        | `pulse`      | DIMMER                        | `_IntField`, `DmxType.showsPulse`           |
| Strobe multiplier (≥1)   | `multiplier` | DIMMER                        | `_IntField`, `DmxType.showsMultiplier`      |
| Blackout on signal loss  | `blackout`   | all except DISABLED           | `CheckboxListTile`, `DmxType.showsBlackout` |
| LED count (1–300)        | `length`     | STRIP                         | `_IntField`, `DmxType.showsStripFields`     |
| Colour order             | `colorOrder` | STRIP                         | dropdown of `kColorOrders`                  |
| Effect settings          | `effects`    | STRIP, DMX_EFFECT             | `_EffectSettings` (ExpansionTile) from `info.strip_effects` / `info.dmx_effects`; only non-default values kept (`setEffectParam`) |
| + Add device / Remove    | —            | cap at `info.max_dmx_devices` | `addDevice`/`removeDevice`                  |

New-device defaults (`DmxDevice.freshDefault`): `{channel:1, type:BINARY, pin:2, level:HIGH, multiplier:1, pulse:10, threshold:127, blackout:true}`.

STRIP/DMX_EFFECT rules (§7.3): `STRIP` is offered only when `info.strip_effects`
is present and disabled on other cards once `info.max_strips` strips exist;
switching to STRIP selects `strip_pins[0]`. `DMX_EFFECT` is offered only when
`info.dmx_effects` is present. Section warnings: more strips than
`max_strips`; a REPEATER together with a DMX_EFFECT. Card warnings: a strip on
`hw.ledPin`/`hw.buttonPin` (SPA parity) and — an app-only addition — a strip
sharing a GPIO with another pin-driving device (firmware STRIP rule 4). The
per-variant ESP32 strip-pin ranges aren't checked client-side: `info.chip`
reports `ESP32` for every variant.

**Preset** → `GET`/`POST /preset`, independent of the config draft, no tab dot

- Loads on first open of the tab (no extra requests to pre-2.3 devices until
  then); the controller is kept alive while the screen is open so unsaved rows
  survive tab switches. Load failure → "This firmware may not support presets"
  + **Retry**.
- Status line from `info.preset_active` (refreshed by the 5 s `/status` poll).
- Rows of channel + value with the SPA's validation messages; **Add channel**,
  **Capture current input** (`GET /dmx-input`, doesn't save), **Save preset**,
  **Clear preset** (danger confirm → `POST /preset {}`).
- `POST /preset` reuses the config controller's credential/401 chain
  (`runAuthenticated`) and toasts (`showToast`); a `400` shows the server's
  `error` text.

**System**

- **Firmware** (only when `info.ota`): a card whose `http://<host>.local/update` URL is a tappable hyperlink that opens the device's OTA page in an external browser (`url_launcher`). No in-app/embedded OTA view — see "Known simplifications".
- **Advanced** (collapsible) → saves `{hw}`: `freq` (min 100), `longPressDelay` (min 500), `ledPin` (≥0), `buttonPin` (≥0), `wifiPowerSave` (switch), `authEnabled` (switch revealing `authUser`/`authPass`).
- **Power & WiFi**: **Reboot** and **Reset WiFi**, each behind a confirm `AlertDialog` (Reset-WiFi styled as danger).

## Client semantics to uphold (contract §5.4, §7.2)

- **Async save:** `POST /config` returns **202**; the client waits ~500 ms then re-`GET /config` (3× retry/backoff) and uses that as the new baseline.
- **Partial, section-scoped:** only the edited section's keys are sent (`generalPayload` / `devicesPayload` / `hwPayload`). `dmx` is sent whole.
- **Dirty tracking:** per-section deep compare (`jsonEncode` of the section payload) of `draft` vs `saved`; Save is disabled when clean/busy (Devices also when empty).
- **Reboot banner** clears via the 5 s `GET /status` poll once the device reports `_needReboot:false`.
- **Auth:** `401` on a mutating call → the client retries the same call with each
  available credential in order — the session's current creds, then those
  **remembered for this host**, then the app-wide **default** (Settings ›
  _Device authentication_) — sending `Authorization: Basic …`. The first set that
  succeeds is adopted for the session and **remembered per host** (so the next
  visit is pre-authenticated). Only when every candidate is rejected does the
  inline credentials prompt appear (pre-filled from the default). The contract
  has **no factory-default credentials** (`hw.authUser`/`hw.authPass` default to
  `""`), so the app's "default" is whatever the user enters in Settings.
  - **Storage:** the default and per-host credentials are kept **encrypted at
    rest** via `flutter_secure_storage` (iOS/macOS Keychain; Android
    Keystore-wrapped AES-GCM) — never in plaintext `shared_preferences`. They are
    decoded once at startup into memory for synchronous reads and written through
    on change. Implementation:
    [device_credentials_store.dart](../lib/features/device_config/data/device_credentials_store.dart).
    macOS requires the Keychain Sharing entitlement (added to both
    `macos/Runner/*.entitlements`).
- **Size/`info.ota`:** respect `info.max_dmx_devices`; show the OTA card only when `info.ota`.

## Known simplifications (vs the web SPA)

- In this config screen the OTA updater's `http://<host>.local/update` URL is a hyperlink that opens the device's OTA page in an external browser (via `url_launcher`, like the Scan list's device IP) rather than embedding the OTA flow in-app.
- Visual styling follows the app's Material 3 theme rather than the firmware's `style.css` (the contract does not mandate CSS; only information architecture + behavior must match).

## Keeping in sync

The contract is **versioned with an append-only changelog** (`API_UX_DESIGN.md`
§2, §10). When the firmware bumps its contract version:

1. Read every changelog entry **newer than** `kSupportedContractVersion`.
2. Apply additive changes to the model / client / UI and this parity table.
3. Bump `kSupportedContractVersion` to match.
4. For a `Breaking` entry, also handle the `configVersion` migration the contract describes.

A codegen approach (generating Dart from the firmware `web/src/types.ts`) was
considered and rejected: the contract doc is the human-authoritative source, is
already versioned, and the schema is small enough to mirror by hand.

## Contract 2.0.0 migration notes (dual 1.x/2.0 compatibility)

No version handshake exists; the app adapts by behavior:

- **Write-only password (§1).** `GET /config` returns `hw.authPass` as `""` on
  2.0; on `POST`, empty means "keep the stored password". The app never displays
  the fetched value (`_PasswordField` starts blank, keyed on
  `DeviceConfigState.savedGeneration`) and on save round-trips the fetched value
  verbatim unless the user typed a new one (`setAuthPassInput`). This is safe on
  1.x too (re-sends the real password, the historical behavior) and is why the
  app never sends a literal empty string as a *new* password. "Remove password"
  = turning `hw.authEnabled` off. A newly typed password is adopted as the
  working Basic-auth credentials immediately, since it can't be read back.
- **413 Payload Too Large (§2).** `POST /config` maps 413 → "Config update too
  large to save."; the 1.x form (500 + body containing "too large") is kept as
  a fallback. Saves stay per-section to remain under the device buffer cap.
- **GPIO sanitization (§3).** The device may silently force an invalid
  `dmx[].pin` entry to `DISABLED` or keep the previous `hw.ledPin`/`buttonPin`.
  The app already re-reads after every save and renders the returned values; it
  additionally appends "(device adjusted some values)" to the save toast when
  the re-read differs from the posted payload (ignoring `hw.authPass`), and
  warns inline before saving via `domain/gpio_rules.dart` (ESP8266: 0–5,
  12–16; ESP32 family: 0–48; only pin-driving types are checked).
- **Host-header validation (§4).** The app addresses devices by IP, so requests
  pass automatically; a 403 maps to a distinct "Device rejected the request
  host" error in `device_config_client.dart`.
- **`info.dmx_dropped_writes` (§5).** Optional; parsed as
  `DeviceRuntimeInfo.droppedWrites` (`int?`, null = not reported) and shown in
  the config-screen header as "DMX drops: N" only when present.
- **Compact JSON (§6).** All parsing is structural; the only substring match on
  a response body is the deliberate 1.x "too large" fallback above.

## Contract 2.1.0–2.3.0 migration notes

All three are `Compatible`; the app detects support from optional fields:

- **2.1.0 STRIP.** `DmxType.strip`; `dmx[]` gains `length` (clamped 1–300),
  `colorOrder` (unknown → `GRB`) and `effects` (integer values only). The app
  always sends `length`/`colorOrder` (older firmware ignores unknown keys, and
  both sides of the "device adjusted some values" comparison go through the
  model, so no false warning) and sends `effects` only when non-empty, with
  keys sorted so the comparison is order-independent. `info.strip_effects`,
  `strip_pins`, `max_strips` are optional (`null` = not reported).
- **2.2.0 DMX_EFFECT.** `DmxType.dmxEffect`, catalogue in `info.dmx_effects`.
  No pin/level; reuses `effects`; disabled by the firmware when a REPEATER is
  configured (warned in the Devices section).
- **2.3.0 default preset.** New `GET/POST /preset` and `GET /dmx-input`
  (client: `getPreset`, `savePreset`, `getDmxInput`); optional
  `info.preset_channels` / `preset_active`. A `400` from `POST /preset` maps to
  the server's error text; the "too large" mapping is limited to `/config`.
