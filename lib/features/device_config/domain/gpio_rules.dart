/// Client-side GPIO validity rules mirroring the firmware's contract-2.0 §3
/// sanitization, so the user is warned before the device silently rejects a
/// pin. Conservative and advisory only — the firmware stays authoritative.
library;

/// True when [pin] is plausibly usable as a GPIO on [chip] (the `info.chip`
/// string reported by the device, e.g. "ESP32", "ESP32-S3", "ESP8266").
bool isValidGpioPin(String chip, int pin) {
  if (pin < 0) return false;
  if (chip.toUpperCase().contains('8266')) {
    // ESP8266: GPIO 6–11 are flash pins; 16 is the highest GPIO.
    return pin <= 5 || (pin >= 12 && pin <= 16);
  }
  // ESP32 family (incl. S2/S3/C3) and unknown chips: 0–48 upper bound.
  return pin <= 48;
}
