# ASL Controller — Flutter App Documentation

Last updated: 2026-12-17

## Purpose and integration status

The Flutter app controls the ASL ESP32 locally over BLE. The current Android
display name is **ASL**; the Flutter project and Android application ID still
use `ssl_controller` and `com.example.ssl_controller`. The Pixel 7 debug APK
completed a bench first pairing with the current ESP32, followed by protocol-v3
authentication, reconnect, app restart, and board reboot/reconnect. Physical
vehicle and adversarial-radio tests remain open.

Firmware: [ASL](../ASL/PROJECT_DOCUMENTATION.md). Exact BLE frames:
[PROTOCOL_V3.md](../ASL/PROTOCOL_V3.md) and
[PAIRING_V1.md](../ASL/PAIRING_V1.md).

## What the app implements

| Area | Behavior |
|---|---|
| First-use permissions | Requests Bluetooth scan/connect, location, and notification permission at startup; the control page requests camera permission for QR capture. Bluetooth scan/connect are required to enter the app. |
| QR scanner | Accepts only `ASL://<BASE_MAC>/<DEVICE_ID>/<P256_PUBLIC_KEY_XY_HEX>` with a six-byte MAC, 8–64-character ID, and 128 hexadecimal public-key characters. Old secret-bearing stickers are invalid. |
| BLE discovery | Filters on both advertised name `ASL` and exact service UUID, then discovers the exact RX/TX characteristics and subscribes to notifications. |
| First pairing | If a public-key QR is saved but no secret exists, sends `PAIR_HELLO`; after a matching `PAIR_READY`, creates and encrypts a new phone secret, verifies `PAIR_OK`, saves the secret, and starts v3 authentication. |
| Normal session | Uses mutual HMAC-SHA256 proof, a fresh session key, and AES-256-GCM for commands and responses with directional sequence checks. |
| Reconnect | While the UI is open, starts scanning immediately, uses two-second scan windows, checks results about every 100 ms, and retries approximately every four seconds while disconnected. |
| Local storage | Keeps pairing and pending secrets in Flutter secure storage. SharedPreferences holds non-secret identity/state metadata and supports one-time migration of older plaintext secrets. |
| Controls | Shows connection and authentication state, manual search and connection, Authenticate retry, Reboot, Alarm ON/OFF, and a diagnostic terminal. Settings offers QR rescan and unpair. |

The firmware also recognizes encrypted `arm`, `disarm`, `status`, and `panic`
commands. The current main control screen exposes the controls listed above;
those other firmware commands are not presented there as buttons.

## QR and physical pairing procedure

The QR contains the board's base MAC, device ID, and P-256 **public** key:

```text
ASL://<BASE_MAC>/<DEVICE_ID>/<P256_PUBLIC_KEY_XY_HEX>
```

The firmware upload hook in `ASL/scripts/generate_device_config.py` creates or
reuses the identity and writes `ASL/qr_codes/asl_<compact-mac>.svg`. The board
private key stays in its firmware and Git-ignored host-side provisioning files;
those files still need production protection. The private key is not in the QR
or APK. The phone creates the shared pairing secret later.

1. Flash the matching firmware. Stop the serial monitor before upload because
   the hook must read the ESP32 base MAC from its USB serial port.
2. Open ASL on the Pixel 7 and scan the new public-key QR. The app validates
   and saves the identity. **At this point the phone is not yet enrolled.**
   Scanning a QR for the same board also clears that phone's old secret.
3. With ESP32 ignition input low, connect GPIO 13 to GPIO 14 for at least five
   seconds, then remove the wire. The board clears its old NVS secret and opens
   a 90-second first-pairing window. A wire left held through reboot does not
   repeatedly clear pairing; GPIO 14 must first be observed low.
4. Connect to `ASL` in the app within the window. An automatic scan may connect
   while the app is open; otherwise use **SEARCH MANUALLY** and **Connect**.
5. Confirm the app reaches **Authenticated**. It first completes encrypted
   first pairing, then protocol-v3 authentication. If `PAIR_LOCKED` appears,
   check that ignition is low, the wire was held and removed, and the 90-second
   window is still open.

The **Reboot** control sends an authenticated `factoryreset` command that
restarts firmware without erasing the pairing. **Unpair All Devices** removes
the phone's secret; the ESP32 keeps its own copy until the GPIO recovery step.
If the pairing receipt is lost after the board stores the new secret, the app
retains a pending secure-storage copy and can try normal authentication on a
subsequent connection.

## Cryptography and BLE transport

| Item | Current value |
|---|---|
| Advertised name | `ASL` |
| Service UUID | `6e400001-b5a3-f393-e0a9-e50e24dcca9e` |
| App-to-device RX | `6e400002-b5a3-f393-e0a9-e50e24dcca9e` |
| Device-to-app TX | `6e400003-b5a3-f393-e0a9-e50e24dcca9e` |
| Requested BLE MTU | 517 bytes; the app checks the negotiated size before sending its pairing frame |
| Pairing secret | 24 bytes from Dart `Random.secure`, base64url-encoded with `ASL-DEV-` prefix |
| First-pairing key exchange | Phone ephemeral P-256 ECDH with the board's QR public key; board checks the phone public point |
| First-pairing encryption | AES-256-GCM, random 12-byte IV, 16-byte tag, and board-identity associated data |
| Pairing confirmation | HMAC-SHA256 receipt over the board challenge using the newly delivered secret |
| Normal authentication | Protocol-v3 client/server HMAC-SHA256 proofs over device identity and fresh nonces |
| Command channel | AES-256-GCM with per-direction sequence counters and authenticated device/direction context |

The app checks the `PAIR_READY` MAC and device ID against the saved QR before
encrypting. The receipt confirms that the other endpoint knows the delivered
secret. During normal sessions, it marks the connection authenticated only
after verifying the ESP32's server proof. Bad tags, wrong sequence, or
unexpected plaintext responses do not become trusted control responses.

For a step-by-step explanation of the public key, private key, phone secret,
ECDH calculation, AES-GCM packet, receipt, and what a BLE observer can see,
read [PAIRING_V1.md](../ASL/PAIRING_V1.md). The QR is the board's public
identity; the HMAC receipt and later authentication are separate checks.

| App display or event | What has actually happened |
|---|---|
| “Device identity saved” after QR scan | The MAC, ID, and public key are saved locally. The ESP32 has not accepted this phone. |
| “Connected” or “Starting encrypted first pairing” | BLE is connected, but commands are not authorized yet. |
| “Paired. Authenticating...” | The board accepted the encrypted secret and the app verified its receipt. Normal session proof is still in progress. |
| “Authenticated” | The app verified the board's protocol-v3 server proof and has a session key for encrypted commands. |
| “Disconnected” | The session key and sequence state are cleared; a later connection must authenticate again. |

BLE discovery fields are routing hints, not cryptographic identity. The app
does not configure Bluetooth bonding or an encrypted GATT link; its pairing
secret and later control payloads are protected at the application layer.
Radio metadata, timing, and approximate packet lengths remain visible.

## Storage and lifecycle

`DualStorageService` uses Flutter secure storage for `asl_device_<mac>` and
`asl_pending_<mac>` secrets. It uses SharedPreferences for paired state, MAC,
public QR key, and a device-ID recovery copy. If an older app left a plaintext
secret in `asl_backup_<mac>` or `asl_paired_secret`, a read migrates it into
secure storage and removes the preference entry. New pairings write no
plaintext secret backup.

The app cancels the old `aslAutoConnect` WorkManager task at startup and stops
an older foreground scanner during initialization. It reconnects only while
the user-facing app is open; closing the app does not relaunch it or initiate
a supported background reconnect. The firmware keeps an already-authorized
ignition relay latched for the current ignition-on cycle after BLE loss; a new
cycle requires authentication again. **Reboot** restarts the ESP32 but retains
its NVS pairing secret; **Unpair All Devices** removes the phone's secret but
does not reset the board. Only the physical GPIO recovery step clears the
board's copy for re-enrollment.

Main files:

| File | Responsibility |
|---|---|
| `ssl_controller/lib/main.dart` | Startup, Android permissions, legacy scheduled-task cancellation |
| `ssl_controller/lib/services/ble_service.dart` | Scan, connect, pairing, authentication, secure commands, reconnect |
| `ssl_controller/lib/services/crypto_service.dart` | P-256 ECDH, AES-GCM, HMAC, sequence-bound envelopes |
| `ssl_controller/lib/services/dual_storage_service.dart` | Secure secret and pending-secret persistence, metadata, legacy migration |
| `ssl_controller/lib/screens/qr_scanner_screen.dart` | Camera capture and public-key QR feedback |
| `ssl_controller/lib/screens/control_panel_screen.dart` | Connection state, search, controls, diagnostic terminal |
| `ssl_controller/lib/screens/settings_screen.dart` | Re-scan and phone-side unpair |

## Build, install, and verify

Use Java 17 and run from `ASL-APP/ssl_controller`:

```bash
/Users/dolanbairagi/develop/flutter/bin/flutter pub get
/Users/dolanbairagi/develop/flutter/bin/flutter analyze
/Users/dolanbairagi/develop/flutter/bin/flutter test
JAVA_HOME=/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home \
GRADLE_OPTS=-Dorg.gradle.daemon=false \
  /Users/dolanbairagi/develop/flutter/bin/flutter build apk --debug --target-platform android-arm64
/Users/dolanbairagi/Library/Android/sdk/platform-tools/adb devices
/Users/dolanbairagi/Library/Android/sdk/platform-tools/adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

`-r` preserves installed app data. The current debug APK is at
`build/app/outputs/flutter-apk/app-debug.apk`. If more than one Android device
is attached, add `-s <device-serial>` to the `adb install` command. If Gradle
times out during packaging, use
[APK_BUILD_TROUBLESHOOTING.md](APK_BUILD_TROUBLESHOOTING.md).

## Boundaries and follow-up

- Bench pairing and reconnect passed with the Pixel 7, but hostile-client,
  fake-QR, relay, jamming, and vehicle wiring tests remain open.
- A nearby phone with the correct public QR can race the owner for first
  enrollment during the physical window; the ESP32 does not yet have a
  board-verifiable owner-phone identity.
- A copied public QR alone does not authenticate after pairing. Replacing the
  QR can redirect first pairing to a counterfeit device.
- Secure boot, flash encryption, and NVS encryption are not enabled on the
  bench ESP32. The phone has a debug build, and the current Gradle release
  configuration still uses the debug signing key.
- Android may throttle scans. iOS has not been field-tested.
- `workmanager` and `flutter_foreground_task` remain dependencies for legacy
  state cleanup, although active background reconnect is disabled.

The detailed security backlog is
[PAIRING_SECURITY_RISKS.md](../ASL/PAIRING_SECURITY_RISKS.md). Production
hardware and app signing are separate release tasks.
