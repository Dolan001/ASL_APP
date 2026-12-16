# ASL Controller — Current Project Status

Last updated: 2026-09-03

## Current State

The Flutter app is coordinated with the ESP32 protocol-v3 firmware.

- Static analysis passes with no issues.
- Flutter tests pass.
- ARM64 debug APK builds successfully with Java 17.
- Latest APK is update-installed on Samsung Galaxy S10e
  (`R58M75QZ0EJ`, Android 12).
- Existing app data and pairing are preserved by `adb install -r`.
- The ESP32 credential was rotated during firmware upload. The preserved phone
  pairing is intentionally stale until the user unpairs and scans the new
  firmware-generated QR.

## Implemented Features

- Strict three-part QR pairing.
- Per-device secret architecture with no batch secret in the APK.
- Secure-only secret storage for new writes.
- One-time migration and erasure of legacy plaintext secrets.
- Exact ASL name and service UUID scan filtering.
- Exact BLE service and characteristic discovery.
- Protocol-v3 mutual HMAC-SHA256.
- Fresh HMAC-derived 256-bit session key per connection.
- AES-256-GCM encryption and authentication for every command and response.
- Strict per-direction sequence checking against replay and reordering.
- Constant-time server-proof verification.
- Automatic authentication immediately after connection.
- Immediate foreground reconnect scan with detection-driven connection.
- Manual search and explicit authentication retry.
- Alarm on/off and reset controls.
- Unpair and re-scan workflow.
- Explicit legacy-firmware and obsolete-sticker messages.

## Current Reconnect Behavior

Reconnect works while the user-facing app is open:

1. Scan starts immediately after initialization or disconnect.
2. Scan window is two seconds.
3. Results are checked every 100 ms.
4. The app connects as soon as an ASL service is detected.
5. If not found, the next cycle is scheduled every four seconds.
6. Service discovery and protocol-v3 authentication follow automatically.

The previous minimum delay of roughly eight seconds—five seconds before the
first scan plus a fixed three-second wait—has been removed.

## Current App-Close Behavior

The app no longer launches itself after the user closes it.

- WorkManager's old `aslAutoConnect` periodic task is cancelled at startup.
- An old foreground scanner service is stopped during BLE initialization.
- `FlutterForegroundTask.launchApp('/')` has been removed.
- Background BLE reconnect is intentionally not attempted by a second Flutter
  isolate.

Firmware now keeps an already-authorized ignition relay latched until ignition
is switched off, so loss of the app process does not stop a running vehicle.

## QR and Pairing Status

Active format:

```text
ASL://<BASE_MAC>/<DEVICE_SECRET>/<DEVICE_ID>
```

Active generated sticker (firmware project only):

```text
/Users/dolanbairagi/Documents/PlatformIO/Projects/ASL/qr_codes/asl_6825dd31fa48.svg
```

The app-side generator has been removed. Old stickers and the phone's old
pairing cannot authenticate the currently flashed credential.

The QR scanner now throws a visible obsolete-format error for two-part
stickers. It no longer returns a false “credentials saved” success.

## Security Status

- A QR from another ESP32 cannot authenticate this ESP32.
- A raw BLE connection does not grant control.
- A copied instance of the correct QR can authenticate and must be protected.
- `DEVICE_SECRET` is not transmitted in `HELLO` or `AUTH`.
- The app verifies an ESP32 server proof before trusting the connection.
- Commands and responses are encrypted and integrity-protected with AES-GCM.
- Captured secure envelopes cannot be replayed because sequence and session
  keys are checked.
- Session keys are erased on disconnect/authentication failure.
- Legacy firmware rejection suppresses reconnect storms and shows a firmware
  update message.

## Recently Resolved Issues

### QR scan did not advance to discovery

After successful QR capture, the control screen now refreshes paired state and
starts scanning.

### Connect returned to the connection page

The app now authenticates automatically immediately after receiving the
protocol-v3 `HELLO` response.

### Legacy firmware incompatibility

Protocol-v3 firmware was built and flashed to the ESP32. The app also detects
legacy rejection and stops automatic reconnect attempts.

### “Unknown device” after scanning repository sticker

The repository PNG was an obsolete two-part sticker with a different secret.
The firmware upload now creates the only active three-part SVG under
`ssl/qr_codes`.

### Obsolete QR falsely reported success

`saveDeviceFromQR()` previously returned without saving when it received two
parts, while the scanner displayed success. It now throws a specific,
user-visible error.

### App closure dropped ignition relay

Root cause was firmware tying the relay directly to the live authenticated BLE
connection. Firmware now latches authorization for the current ignition-on
cycle.

### App reopened itself

Root cause was the foreground task calling `launchApp('/')` after finding the
ASL advertisement. Forced launch and legacy periodic wake-up are disabled.

### Slow automatic reconnect

The delayed fixed-window scan loop was replaced with an immediate,
detection-driven scan cycle.

### APK packaging timeout

Observed failure:

```text
:app:packageDebug
java.io.IOException: Operation timed out
```

Confirmed recovery:

1. Stop stale Gradle daemons.
2. Run `flutter clean`.
3. Run `flutter pub get`.
4. Run analysis and tests.
5. Build with Java 17 and `GRADLE_OPTS=-Dorg.gradle.daemon=false`.

Full runbook: [APK_BUILD_TROUBLESHOOTING.md](APK_BUILD_TROUBLESHOOTING.md).

## Build Commands

```bash
cd /Users/dolanbairagi/Documents/PlatformIO/Projects/ASL-APP/ssl_controller

/Users/dolanbairagi/develop/flutter/bin/flutter analyze
/Users/dolanbairagi/develop/flutter/bin/flutter test

JAVA_HOME=/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home \
GRADLE_OPTS=-Dorg.gradle.daemon=false \
  /Users/dolanbairagi/develop/flutter/bin/flutter build apk \
  --debug \
  --target-platform android-arm64
```

Install:

```bash
/Users/dolanbairagi/Library/Android/sdk/platform-tools/adb \
  -s R58M75QZ0EJ \
  install -r build/app/outputs/flutter-apk/app-debug.apk
```

## Important Files

| File | Purpose |
|---|---|
| `PROJECT_DOCUMENTATION.md` | Current app design and workflow |
| `APK_BUILD_TROUBLESHOOTING.md` | Confirmed Android packaging recovery |
| `ssl_controller/lib/main.dart` | Startup, permissions, legacy task cancellation |
| `ssl_controller/lib/services/ble_service.dart` | BLE and protocol orchestration |
| `ssl_controller/lib/services/crypto_service.dart` | HMAC/session/AES-GCM crypto |
| `ssl_controller/lib/services/dual_storage_service.dart` | Credential persistence |
| `ssl_controller/lib/screens/qr_scanner_screen.dart` | Strict QR validation UX |
| `ssl_controller/lib/screens/control_panel_screen.dart` | Main UI and reconnect status |

## Known Limitations

- Foreground-only reconnect when the app is intentionally open.
- Android vendor scan throttling can still affect timing.
- iOS is not field-tested.
- Correct QR possession grants access.
- BLE radio metadata and packet timing remain observable; jamming and a live
  transparent relay are outside the protocol's protection.
- Legacy WorkManager/foreground-task packages remain in the dependency graph
  during migration.
- Current KGP warnings will require plugin upgrades before a future Flutter
  release makes built-in Kotlin mandatory.

## Next Priorities

1. Run a timed foreground reconnect test at several distances.
2. Verify app-close/relay-latch behavior on the complete bench wiring.
3. Verify ignition off clears the latch every time.
4. Add QR parser/storage tests using mocked platform storage.
5. Remove legacy background packages after confirming no installed build needs
   migration cleanup.
6. Test release signing and an optimized release APK.
