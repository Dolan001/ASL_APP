# ASL Controller — Flutter App Documentation

Last updated: 2026-12-19

## Purpose and integration status

The Flutter app controls the ASL ESP32 locally over BLE. The current Android
display name is **ASL Controller**; the Flutter project and Android application
ID still use `ssl_controller` and `com.example.ssl_controller`. The Pixel 7 debug APK
completed a bench first pairing with the current ESP32, followed by protocol-v3
authentication, reconnect, app restart, and board reboot/reconnect. Physical
vehicle and adversarial-radio tests remain open.

Firmware: [ASL](../ASL/PROJECT_DOCUMENTATION.md). Exact BLE frames:
[PROTOCOL_V4.md](../ASL/PROTOCOL_V4.md),
[PROTOCOL_V3.md](../ASL/PROTOCOL_V3.md), and
[PAIRING_V1.md](../ASL/PAIRING_V1.md).

## What the app implements

| Area | Behavior |
|---|---|
| First-use permissions | Requests Bluetooth scan/connect and location at startup; the control page requests camera permission for QR capture. Notification permission is requested only when the user enables background reconnect in Settings. Bluetooth scan/connect are required to enter the app. |
| QR scanner | Accepts only `ASL://<BASE_MAC>/<DEVICE_ID>/<P256_PUBLIC_KEY_XY_HEX>` with a six-byte MAC, 8–64-character ID, and 128 hexadecimal public-key characters. Old secret-bearing stickers are invalid. |
| BLE discovery | Uses live scan results and filters on both advertised name `ASL` and exact service UUID, then discovers the exact RX/TX characteristics and subscribes to notifications. A manual search owns the scanner for its five-second timeout; periodic automatic reconnect pauses during that search and then resumes. Prior scan results cannot trigger a connection to a sleeping ESP32. |
| First pairing | If a public-key QR is saved but no secret exists, sends `PAIR_HELLO`; after a matching `PAIR_READY`, creates and encrypts a new phone secret, verifies `PAIR_OK`, saves the secret, and starts v3 authentication. |
| Normal session | Uses mutual HMAC-SHA256 proof, a fresh session key, and AES-256-GCM for commands and responses with directional sequence checks. |
| Reconnect | **Allow automatic connection** turns on after a new pairing. When on, the visible app scans and reconnects. Existing saved off choices remain off. Background reconnect is separately off by default; if both are on, an Android `connectedDevice` service reconnects and authenticates while the UI is closed. The UI and service take turns owning the BLE connection; details are in Storage and lifecycle below. |
| Connection timeout | Android error 147 means a BLE connection timed out, including when an ESP32 stops advertising during a power saving transition. Automatic reconnect logs the first two failures and retries; after three consecutive failures the UI shows the underlying error. Manual connection failures remain visible immediately. |
| Reboot recovery | After an authenticated Reboot command, the visible app waits three seconds for the device to restart before scanning again. During this expected transition it says the device is rebooting and reconnecting; ordinary first and second automatic retries use a neutral reconnecting message. Repeated failures still show the underlying error. |
| Bluetooth transitions | The app observes the phone's Bluetooth adapter state, pauses scans while it is off or starting, clears old device rows, and resumes automatic discovery when it is ready. Search and Connect stay disabled while Bluetooth is unavailable. Scan rows expire when a fresh scan no longer sees ASL. |
| Interrupted secure write | If the BLE link drops during an automatic secure command, the app clears the old GATT handles and reconnects. A manually requested command still reports that its delivery failed; the app does not assume the ESP32 executed it. |
| Power saving sleep | Settings reads the ESP32's persisted sleep setting after authentication and changes it with an encrypted command and confirmed encrypted reply. The switch is unavailable while disconnected or before the value is verified. It defaults off. When on, the ESP32 disconnects and sleeps after ignition is off for five seconds; Bluetooth cannot wake it. Ignition, vibration, or the physical recovery wire is needed before reconnecting or turning the setting off. |
| Start control | Authentication alone does not enable ignition. While GPIO 27 is HIGH, the v4 ESP32 sends an encrypted `START_REQUEST` nonce. The app sends encrypted `authorize_start:<nonce>` only when **Allow automatic connection** is on. The ESP32 latches authorization only for that ignition cycle. |
| App lock | A separate Settings switch enables biometric or phone PIN verification when opening or returning to the app. It defaults off. It guards the UI; opted-in background work can still authorize ignition while **Allow automatic connection** is on. |
| Local storage | Keeps pairing and pending secrets in Flutter secure storage. SharedPreferences holds non-secret identity, BLE address, and lifecycle metadata and supports one-time migration of older plaintext secrets. Only one device is active at a time, although older credentials may remain saved until **Clear Saved Pairings** is used. |
| Controls | Shows connection and authentication state, manual search and connection, and a diagnostic terminal. While connected but unauthenticated, only Authenticate is shown; after authentication, only Reboot and Alarm ON/OFF are shown. The confirmation uses device-level wording and keeps pairing. Settings offers QR rescan, **Current Device**, **Clear Saved Pairings**, **Allow automatic connection**, background reconnect, power saving sleep, and app lock. The background notification contains status only. |
| Event sounds | Four different bundled tones mark verified pairing, phone-side unpairing, successful authentication/connection, and loss of an authenticated BLE link. They play in the visible app and in the opted-in Android background service using media volume. UI/background handoff is silent; sounds are rate-limited and do not affect BLE if playback fails. |
| Branding | The ASL lock monogram uses navy `#0B1F3A` and teal `#14DCC5`. Android adaptive/legacy and iOS launcher icons are generated from `branding/asl-launcher-icon.png`; the transparent mark is `branding/asl-lock-navy-teal.png`. The app theme uses navy for primary controls and teal for accents, while green/red retain their connection and alarm meanings. |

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
restarts firmware without erasing the pairing. **Clear Saved Pairings** removes
all saved ASL credentials from the phone; the ESP32 keeps its own copy until the GPIO recovery step.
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
public QR key, a device-ID recovery copy, and the last authenticated Android
BLE remote address for each device. The BLE address is a reconnect hint, not
an authentication credential. If an older app left a plaintext
secret in `asl_backup_<mac>` or `asl_paired_secret`, a read migrates it into
secure storage and removes the preference entry. New pairings write no
plaintext secret backup.

The app cancels the old `aslAutoConnect` WorkManager task at startup.
**Allow automatic connection** turns on when a new pairing succeeds. Existing
saved choices are preserved; an older pairing without this setting stays off
until the user enables it. **App lock** is off by default. Turning automatic
connection off stops scanning, disconnects BLE, and stops the background
service. An active
ignition cycle remains latched until ignition goes LOW. Scanning a new QR or
unpairing turns automatic connection off. An authenticated manual connection
cannot enable ignition without the fresh start command.

**Background reconnect is initially disabled**. Its Settings switch asks for
confirmation and notification permission. It runs only when **Allow automatic
connection** is also on. The ongoing notification shows status but has no switch.
App lock uses the platform biometric or device PIN prompt on opening or
returning to ASL. Enabling or disabling it also requires authentication.

When enabled, the Android foreground service shows an ongoing, low-priority
notification. The visible UI and the service run in separate Flutter engines
and each has its own BLE client. They never use the same GATT connection at
the same time. The app lock gate remains mounted while the UI is hidden.
The service does not launch the UI automatically.

### Foreground and background connection handoff

1. On Home, the UI stops scanning, disconnects its BLE client, and requests
   service reconnect. Foreground restore and background handoff run in order;
   repeated resume callbacks cannot start overlapping restores.
2. The service polls the request and settings every two seconds. If Android
   reports the app is backgrounded but the UI request was missed, the service
   creates that request itself. Both **Background reconnect** and **Allow
   automatic connection** must be on. With either off, it stops BLE work.
3. The notification briefly says **Preparing to reconnect**. A four-second
   settling interval lets the device finish releasing the previous link.
   This was added after Pixel logs showed that a new GATT connection could
   begin before the ESP32 reported the old connection closed, causing a failed
   first attempt and a longer retry.
4. The worker then scans for advertised name `ASL` and the exact service UUID,
   connects, and runs the same mutual authentication and encrypted protocol
   as the UI. Automatic scan windows last three seconds and repeat every four
   seconds while disconnected; the scanner attempts to connect as soon as a
   live match appears. The notification changes to **Authenticated in
   background** only after the device proof succeeds. It can then answer a
   fresh encrypted ignition start request if automatic connection is allowed.
5. On reopening, the UI asks the worker to disconnect, waits up to five
   seconds for its released flag, then stops the service. The worker clears
   its old GATT and authentication state before publishing that flag. If the
   worker held a link, the UI shows **Switching connection to app...** and
   waits four more seconds for the ESP32 and Android BLE stack to finish
   closing the old connection. If the previous background session was
   authenticated, the UI then tries the saved BLE address with a five-second
   connection timeout. If that attempt fails, or no address is saved, it
   resumes service-filtered scanning. Connection callbacks and notifications
   from an older GATT client cannot clear the new client state. Normal
   authentication runs again on the new UI connection.

This is a **new connection** when the UI opens, not a transfer of the live
background GATT session or its terminal history. A zero-reconnect handoff
would require the service to remain the sole BLE owner and route status,
terminal output, and commands to the visible UI. That design is still open.
If background reconnect is off, closing ASL disconnects and stops scans.

**Ready to reconnect when ASL is closed** means the service is running but
idle while the app is visible. **Preparing to reconnect** is the intentional
background settling period. **Switching connection to app...** is the
foreground settling period. **Searching/Scanning for ASL** means the worker has no
authenticated link yet; check Bluetooth, board power, advertising, and the
device's power saving mode if that state persists. A sleeping ESP32 does not
advertise and must wake by ignition, vibration, or the recovery wire.

The phone has one active ASL device at a time. Scanning another device's QR
selects it as the active device, while older credentials may remain in secure
storage. Settings shows the current device and **Clear Saved Pairings** removes
all ASL credentials held on the phone. The device's own pairing remains until
the physical pairing reset.

The updated APK was installed on the Pixel 7. Settings showed the switch off,
tapping it opened the confirmation, declining left the service off, and sending
ASL to Home left no Android service running. After the user enabled the switch,
the service stayed running and its notification changed to **Authenticated in
background** after ASL was sent to Home. The sound-enabled build was also
observed authenticating in both the visible app and background service, with
Android reporting completion of its short audio playback. The louder media-volume
sound build also completed a connection tone after background authentication.
On the Pixel 7 bench with protocol v4, manual authentication with **Allow
automatic connection** off left the ignition relay off. Turning it on authorized the next
ignition cycle, and turning it off again blocked a later cycle. With app lock
on, the phone prompt unlocked ASL once without looping. With both reconnect
switches on and ASL closed, the Android service and notification remained
active and the relay energized after background authentication. Returning GPIO
27 LOW and turning **Allow automatic connection** off stopped the service. The phone's
pairing remained saved throughout these checks.
In the later handoff check with power saving OFF and GPIO 27 LOW, the first
foreground restore authenticated and then dropped once because the worker had
not finished closing its GATT link. The released-flag handshake removed that
drop in the next bench test. A subsequent repeat exposed a missed UI Home
request: the notification stayed **Ready to reconnect when ASL is closed**
while Android reported the app on Home. The service-side foreground-state
check made it reconnect. After the four-second settling interval was added,
the user observed **Authenticated in background** in about 5–10 seconds with
no repeated reconnect in that test. This is a bench observation, not a
guaranteed reconnect time or a completed long-duration reliability test.
In a later Pixel test, reopening directly after a background connection
produced an Android GATT disconnect during service discovery and a long
retry. The foreground settling interval and old-client callback guard were
added to address that sequence. With GPIO 27 LOW and power saving OFF, two
consecutive Home-to-app cycles then stayed authenticated after reopening;
the user observed background authentication in about 5–10 seconds without
a long retry. Longer and adverse-condition testing remains open.
Switch-off, swipe-away, screen-off, Bluetooth loss, and OS service-stop recovery
need separate acceptance checks. A user-initiated Android **Force stop**,
revoked Bluetooth permission, disabled Bluetooth, or an OS decision to stop the service prevents continued reconnect
until ASL is opened again. The service is Android-specific; iOS background
behavior is not implemented or tested.

Background authentication follows the same start rule as foreground
authentication: if ignition is high and the paired phone is in BLE range,
the app can authorize that cycle only while **Allow automatic connection** is on. The
firmware keeps an already-authorized ignition relay latched for the current
ignition-on cycle after BLE loss; a new cycle requires a fresh request and
authorization. **Reboot** restarts
the ESP32 but retains its NVS pairing secret; **Clear Saved Pairings** removes
all saved ASL credentials from the phone but does not reset the board. Only the physical GPIO
recovery step clears the board's copy for re-enrollment.

Main files:

| File | Responsibility |
|---|---|
| `ssl_controller/lib/main.dart` | Startup, Android permissions, legacy scheduled-task cancellation |
| `ssl_controller/lib/services/ble_service.dart` | Scan, connect, pairing, authentication, secure commands, reconnect, serialized BLE handoff |
| `ssl_controller/lib/services/foreground_task_service.dart` | Android background worker, notification status, reconnect recovery, connection release signal |
| `ssl_controller/lib/services/crypto_service.dart` | P-256 ECDH, AES-GCM, HMAC, sequence-bound envelopes |
| `ssl_controller/lib/services/dual_storage_service.dart` | Secure secret and pending-secret persistence, active device, BLE address hint, all-credential clearing, legacy migration |
| `ssl_controller/lib/screens/qr_scanner_screen.dart` | Camera capture and public-key QR feedback |
| `ssl_controller/lib/screens/control_panel_screen.dart` | Connection state, search, controls, diagnostic terminal |
| `ssl_controller/lib/screens/settings_screen.dart` | Current device, QR rescan, clear saved pairings, reconnect and app-lock settings |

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
- `workmanager` remains for legacy scheduled-task cleanup;
  `flutter_foreground_task` now runs Android background reconnect and requires
  an ongoing notification. Background scanning can use more battery.

The detailed security backlog is
[PAIRING_SECURITY_RISKS.md](../ASL/PAIRING_SECURITY_RISKS.md). Production
hardware and app signing are separate release tasks.
