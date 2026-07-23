# ASL Controller — Flutter App Project Documentation

## Overview

Commercial Flutter application for controlling the ASL (Advanced Security Lock) ESP32 device via BLE. Uses per-device unique secrets (no batch shared secret), QR-based pairing with 3-part format, challenge-response authentication, and auto-reconnect.

**Current Status:** ✅ **Production-ready APK built and field-tested on Samsung Galaxy S10e.**
- Per-device secret architecture — no batch `APP_SECRET` in APK
- Dual storage (secure + SharedPreferences) survives app restart, OS updates, keystore corruption
- Auto-reconnect with 1-second initial delay, 5-second periodic scan
- Exact-match CHECK protocol — no takeover, no runtime registration
- Clean commercial UI: no custom command field, 5 control buttons only
- Conditional UI: unpaired state shows QR prominently; paired state shows auto-scan spinner
- WorkManager background wake-up every 15 minutes (minimum supported frequency)

---

## Architecture

### Project Structure

```
ssl_controller/
├── android/                    # Android platform code
│   ├── app/
│   │   ├── build.gradle.kts    # App-level build (compileSdk 36, Kotlin)
│   │   └── src/main/
│   │       └── AndroidManifest.xml
│   └── build.gradle.kts        # Root build (forces compileSdk 34 for subprojects)
├── ios/                        # iOS platform code (ready for next phase)
├── lib/
│   ├── main.dart              # App entry + WorkManager initialization
│   ├── models/
│   │   ├── ble_device.dart     # BLE scan result model
│   │   └── device_state.dart   # Connection/auth/armed state model
│   ├── screens/
│   │   ├── control_panel_screen.dart    # Main UI (status bar, scan/controls, terminal)
│   │   ├── qr_scanner_screen.dart       # QR code scanner (mobile_scanner)
│   │   └── settings_screen.dart        # Paired devices, scan QR, unpair all
│   ├── services/
│   │   ├── ble_service.dart     # BLE connect, scan, auto-reconnect, challenge-response
│   │   ├── crypto_service.dart  # SHA256 response computation (AES removed)
│   │   ├── dual_storage_service.dart   # FlutterSecureStorage + SharedPreferences
│   │   ├── background_service.dart       # WorkManager callback handler
│   │   └── ble_logger.dart      # Terminal log stream
│   └── widgets/
│       └── terminal_widget.dart # Real-time log display
├── pubspec.yaml               # Dependencies
└── test/                      # Flutter tests (placeholder)
```

### Key Services

#### BLEService (`lib/services/ble_service.dart`)
**Singleton pattern** — one instance shared across the app.

**Responsibilities:**
- BLE scan, connect, disconnect
- Auto-reconnect timer (5s periodic, 1s initial delay after disconnect)
- Challenge-response authentication flow
- Exact-match CHECK protocol (no REGISTER, no takeover)
- Memory cache for current session (`_lastKnownMac`, `_deviceSecret`, `_deviceId`)
- Dual storage reads (secure first, SharedPreferences fallback)

**Auto-Reconnect Flow:**
1. Disconnect → `_cleanup()` preserves cache, waits 1s
2. `_startAutoScan()` sets up `scanResults` listener
3. Every 5s: starts 3s BLE scan, checks for `name == 'ASL'`
4. If found → `stopScan()` → `connect()` → sends CHECK → `CHECK_OK`
5. Status: "Scanning for ASL... (auto-reconnect)" with spinner

**Challenge-Response Flow:**
1. User taps **Token** button → `authenticate()` sends `CHALLENGE`
2. ESP32 replies `CHALLENGE:<nonce>`
3. `CryptoService.computeResponse(nonce, deviceSecret)` → SHA256 hash
4. App sends `RESPONSE:<hash>`
5. ESP32 verifies → `AUTH_OK`

**Debounce Protection:**
- `_isAuthenticating` flag prevents double-CHALLENGE
- Cleared on `AUTH_OK`, `AUTH_FAIL`, `REJECTED`, and `_cleanup()`

#### DualStorageService (`lib/services/dual_storage_service.dart`)
**Writes to both layers:**
- **Primary:** `FlutterSecureStorage` (encrypted, but can fail on Samsung/Android keystore issues)
- **Backup:** `SharedPreferences` (unencrypted but reliable, survives keystore corruption)

**Keys per MAC:**
- `asl_device_<normalized_mac>` — secret (secure storage)
- `asl_backup_<normalized_mac>` — secret (SharedPreferences)
- `asl_deviceid_<normalized_mac>` — deviceId (secure storage)
- `asl_backupid_<normalized_mac>` — deviceId (SharedPreferences)

**Global keys:**
- `asl_is_paired` — boolean
- `asl_paired_mac` — MAC string

**Read logic:**
1. Try secure storage first
2. If null/empty, fallback to SharedPreferences

#### CryptoService (`lib/services/crypto_service.dart`)
**Responsibility:** Compute `SHA256(nonce + DEVICE_SECRET)`
- Uses `crypto` package (Dart native, no platform channel)
- Returns 64-character hex string
- Per-device secret passed as parameter (not global constant)
- AES encryption removed (was causing ESP32 heap instability)

#### BackgroundService (`lib/services/background_service.dart`)
**WorkManager callback:**
- Task name: `aslAutoConnect`
- Action: sets `asl_should_reconnect` boolean flag in SharedPreferences
- Frequency: 15 minutes (minimum supported by Android WorkManager)
- Constraints: `NetworkType.notRequired` (no network needed)
- **Limitation:** Does NOT perform BLE scan in background (Android 10+ restriction). Serves only as a lightweight wake-up signal to bring app to foreground where BLE scanning can resume.

---

## Dependencies (`pubspec.yaml`)

| Package | Version | Purpose |
|---|---|---|
| `flutter_blue_plus` | ^1.36.8 | BLE scan, connect, read/write/notify |
| `crypto` | ^3.0.6 | SHA256 hash computation |
| `flutter_secure_storage` | ^9.2.4 | Encrypted secret storage (primary) |
| `shared_preferences` | ^2.2.2 | Unencrypted secret storage (backup) |
| `workmanager` | ^0.5.2 | Background periodic wake-up |
| `permission_handler` | ^11.4.0 | BLE, location, camera permissions |
| `mobile_scanner` | ^3.5.7 | QR code scanning |

**Removed packages:**
- `encrypt` — AES encryption removed due to ESP32 heap instability

---

## QR Code Format (3-Part)

Each ASL device box has a QR sticker with this format:
```
ASL://<MAC_ADDRESS>/<DEVICE_SECRET>/<DEVICE_ID>
```

**Example:**
```
ASL://68:25:DD:31:FA:48/ASL-DEV-a1b2c3d4e5f6/ASL-ID-12345678
```

**Parts:**
- `ASL://` — Protocol prefix
- `68:25:DD:31:FA:48` — Device factory MAC address (used for recognition)
- `ASL-DEV-a1b2c3d4e5f6` — Per-device secret (used for challenge-response hash)
- `ASL-ID-12345678` — Per-device ID (used for exact-match CHECK)

**Old 2-part format removed:** `ASL://MAC/SECRET` is no longer valid.

---

## UI Design

### ControlPanelScreen — Main Page

**Status Bar (top, always visible):**
- Bluetooth icon: green = connected, red = disconnected
- "Connected" / "Disconnected" text
- "Authenticated" / "Unauthorized" subtext (when connected)
- Disconnect button (when connected)

**Unpaired State (`!_isPaired`):**
```
┌─────────────────────────────────────┐
│ 🔵 Welcome to ASL Controller        │
│    Scan QR sticker on device box    │
│                                     │
│    [  Scan QR Code  ]               │
└─────────────────────────────────────┘
```

**Paired State (`_isPaired`):**
```
┌─────────────────────────────────────┐
│ 🔵 Paired to ASL                    │
│    MAC: 68:25:dd:31:fa:48           │
│                                     │
│    [Scanning for ASL... 🔄]         │
│    [SEARCH MANUALLY]                │
│                                     │
│    ASL      RSSI: -47 dBm    [Connect]
└─────────────────────────────────────┘
```

**Connected + Authenticated:**
```
┌─────────────────────────────────────┐
│ 🟢 Connected    🟢 Authenticated      │
│                                     │
│ [Token] [Set Token] [Reset]         │
│ [Alarm ON] [Alarm OFF]              │
│                                     │
│ ┌──────────────────────────┐          │
│ │ Terminal Log Output      │          │
│ └──────────────────────────┘          │
└─────────────────────────────────────┘
```

**Connected + Not Authenticated:**
```
┌─────────────────────────────────────┐
│ 🔵 Connected    🟠 Unauthorized     │
│                                     │
│ 🟠 Authentication Required          │
│    Tap the Token button to auth     │
│                                     │
│ [Token] ...                         │
└─────────────────────────────────────┘
```

### SettingsScreen

- Paired devices list (MAC addresses)
- **Scan New QR Code** button
- **Unpair All Devices** button (red, danger zone)
- Unpair confirmation dialog
- After unpair → returns to ControlPanelScreen (welcome page)

---

## Screens / User Flows

### First-Time Setup (Unpaired)
1. Open app → "Welcome to ASL Controller" with Scan QR button
2. Tap Scan QR → camera opens
3. Scan QR sticker `ASL://MAC/SECRET/ID` (3 parts)
4. App saves deviceSecret + deviceId → stores in dual storage
5. UI switches to "Paired to ASL" with auto-scan spinner
6. Ignition ON → ESP32 advertises → app auto-connects
7. App auto-sends CHECK with deviceId:deviceSecret → CHECK_OK
8. Tap Token → challenge-response → AUTH_OK

### Normal Use (Paired)
1. Open app → "Paired to ASL" + auto-scan spinner
2. Ignition ON → auto-connects within 5–10 seconds
3. App auto-sends CHECK → CHECK_OK
4. Tap Token → challenge-response → AUTH_OK
5. Ignition relay ON
6. Disconnect (walk away) → app shows "Scanning for ASL..."
7. Return to car → auto-reconnects within 5–10 seconds
8. Tap Token again → AUTH_OK

### Lost Phone Recovery
1. New phone downloads app
2. Touch wire stubs (GPIO 13→14) on ASL device for 5 seconds
3. ESP32 reboots (token/passkey cleared, hardcoded identity preserved)
4. New phone scans QR sticker
5. Pairs normally → CHECK sends deviceId:deviceSecret → CHECK_OK

### Unpair (From Settings)
1. Connected → open Settings
2. Tap "Unpair All Devices"
3. Confirm dialog
4. App disconnects from ESP32 → clears all storage
5. Returns to welcome page
6. ESP32 restarts advertising (disconnected)
7. Can re-pair with same or different phone

---

## Platform-Specific Notes

### Android
- **compileSdk:** 36 (app level), 34 (subprojects via `afterEvaluate`)
- **Permissions:** `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`, `LOCATION`, `CAMERA`
- **Background:** WorkManager 15-min periodic task (cannot scan BLE in background)
- **Samsung-specific:** `flutter_secure_storage` often fails on Samsung keystore → SharedPreferences backup essential
- **APK size:** ~84.9MB (includes Flutter engine + all dependencies)

### iOS (Deferred)
- Code uses cross-platform `flutter_blue_plus` — iOS implementation is `CBCentralManager` backend
- No platform-specific code in app layer
- Will need iOS-specific permission strings in `Info.plist`
- Will need App Store BLE usage justification
- iOS BLE background restrictions similar to Android

---

## Build & Deployment

### Build Commands
```bash
# Flutter clean build
flutter clean && flutter build apk --release

# Output: build/app/outputs/flutter-apk/app-release.apk (~84.9MB)

# Install to Android device
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

### Build Fixes Applied
- `mobile_scanner` compileSdk 34 conflict: Fixed via `android/build.gradle.kts` `afterEvaluate` forcing all subprojects to `compileSdk 34`
- Kotlin Gradle Plugin (KGP) warning: Non-breaking, plugins will need update in future Flutter versions

---

## Critical Bugs Resolved

### 1. REJECTED Reconnect Loop — FIXED
**Root cause:** `_cleanup()` had fire-and-forget `.then()` immediate scan. After REJECTED → disconnect → immediate scan → reconnect → REJECTED → infinite loop.
**Fix:** Removed immediate scan. Added 1-second delay before starting safe periodic scan.

### 2. Double AUTH_FAIL on Reconnect — FIXED
**Root cause:** Auto-CHALLENGE in MAC handler + manual Token tap created race condition. Two nonces generated, responses crossed.
**Fix:** Removed auto-CHALLENGE from MAC handler. Clean single-path: user taps Token → CHALLENGE → RESPONSE → AUTH_OK.

### 3. `_deviceId` Lost on Reconnect — FIXED
**Root cause:** `connect()` unconditionally loaded `_deviceId` from storage, overwriting memory cache with null if storage read failed.
**Fix:** Only load from storage if memory cache is empty.

### 4. `_isAuthenticating` Flag Leak — FIXED
**Root cause:** Disconnect before notification arrived left flag `true` forever.
**Fix:** Cleared in `_cleanup()`, REJECTED handler, and AUTH_FAIL handler.

### 5. Auto-Scan Listener Missing — FIXED
**Root cause:** `_startAutoScan()` called `startScan()` but never set up `scanResults` listener. `_scannedDevices` stayed empty.
**Fix:** Added listener setup identical to `startScan()`.

### 6. Unpair Doesn't Disconnect — FIXED
**Root cause:** `unpairAll()` cleared storage but didn't call `disconnect()`. ESP32 stayed connected, advertising stopped.
**Fix:** `disconnect()` called first, then storage cleared.

### 7. Stuck on Welcome Page After QR — FIXED
**Root cause:** `_scanQR()` never refreshed `_isPaired`. UI stayed on welcome page.
**Fix:** Added `_checkPairedStatus()` after QR scan.

### 8. Settings Screen Stays Open After Unpair — FIXED
**Root cause:** Dialog popped but SettingsScreen remained.
**Fix:** Second `Navigator.pop(context)` to return to ControlPanelScreen.

### 9. SEARCH MANUALLY Button Hidden — FIXED
**Root cause:** Button in `if/else` with auto-scan spinner. Since auto-scan always runs when disconnected, button was permanently hidden.
**Fix:** Button moved outside conditional, always visible alongside spinner.

### 10. Batch APP_SECRET Security Risk — FIXED
**Root cause:** Single shared secret in APK allowed attacker to authenticate to ANY device after reverse engineering.
**Fix:** Completely removed `APP_SECRET` constant. Replaced with per-device `DEVICE_SECRET` + `DEVICE_ID` parsed from QR code. No shared secret exists in APK.

### 11. Base MAC Mismatch — FIXED
**Root cause:** BLE MAC (`ESP_MAC_BT`) = Base MAC + 2. QR sticker showed base MAC, but ESP32 reported BLE MAC, causing "Unknown device" on every auto-reconnect.
**Fix:** Firmware changed to `ESP_MAC_WIFI_STA`. App now receives base MAC matching QR sticker.

---

## Design Decisions

### 1. Per-Device Secrets Over Batch Secret
**Why:** Batch `APP_SECRET` in APK allowed any attacker who reverse-engineered the APK to authenticate to ANY car in the batch. Per-device hardcoded secrets ensure compromising one device doesn't affect others.

**Tradeoff:** More complex manufacturing (unique QR per device). Mitigation: Pre-build script auto-generates everything.

### 2. No REGISTER Command — Pre-Paired at Factory
**Why:** Device is "pre-paired" at upload time via hardcoded `DEVICE_ID` + `DEVICE_SECRET`. No runtime registration needed.
- Simplifies protocol
- Eliminates takeover attacks
- Wire reset clears token/passkey but preserves hardcoded identity

### 3. Exact-Match CHECK, No Takeover
**Why `CHECK_OK:REPLACED` was removed:**
- Allowed new phone to replace old pairing automatically
- Created security risk: thief with QR could take over if owner away
- Now only exact deviceId+deviceSecret match is accepted

### 4. Dual Storage Over Secure-Only
**Why:** `flutter_secure_storage` fails silently on Samsung/Android due to keystore corruption after OS updates. `SharedPreferences` is unencrypted but reliable and survives keystore issues.
**Tradeoff:** Secret is in plaintext in app data backup. Mitigation: physical device security, per-device isolation (one device compromised ≠ all).

### 5. Auto-Scan Every 5s (Foreground Only)
**Why:** Android 10+ restricts background BLE scanning. WorkManager serves as lightweight wake-up signal only.
**Tradeoff:** Auto-reconnect only works when app is open or phone is woken by WorkManager. Not true background operation.

### 6. First-Scan-Only QR UX
**Why:** User found re-scanning annoying after every disconnect. QR scanner hidden after first successful pair.
**Tradeoff:** If app is uninstalled and reinstalled without unpairing, QR is not visible. Mitigation: "Unpair" button in Settings resets to first-time state.

### 7. Manual Token Tap (Not Auto-Auth)
**Why:** User explicitly requested manual tap for security. Even after reconnect, user must tap Token.
**Tradeoff:** Less convenient. Security benefit: explicit user consent for each auth session.

### 8. No Custom Command Field
**Why:** For a commercial product, custom command field looks unfinished and allows users to send malformed commands.
**Tradeoff:** Power users lose flexibility. Mitigation: All normal commands covered by 5 buttons.

---

## Known Limitations

| Limitation | Impact | Mitigation |
|---|---|---|
| iOS not tested | iOS BLE behavior may differ | Code is cross-platform, iOS build next |
| Background BLE restricted | Auto-reconnect only when app open | WorkManager 15-min wake-up signal |
| APK size 84.9MB | Large download | Flutter engine + dependencies; no easy reduction |
| Samsung keystore flaky | Secure storage may fail | SharedPreferences fallback |
| No cloud backup | Phone loss = re-scan QR | Dual storage survives most scenarios; wire reset as fallback |
| WorkManager min 15 min | Cannot wake more frequently | Android system limitation |
| KGP plugin warning | Future Flutter versions may fail | Plugin authors must migrate to Built-in Kotlin |

---

## File References

| File | Purpose |
|---|---|
| `lib/main.dart` | App entry, WorkManager initialization |
| `lib/services/ble_service.dart` | BLE connect, scan, auto-reconnect, per-device challenge-response |
| `lib/services/dual_storage_service.dart` | Secure + SharedPreferences dual storage |
| `lib/services/crypto_service.dart` | SHA256 response computation with per-device secret |
| `lib/services/background_service.dart` | WorkManager callback |
| `lib/screens/control_panel_screen.dart` | Main UI |
| `lib/screens/qr_scanner_screen.dart` | QR scanner (3-part format) |
| `lib/screens/settings_screen.dart` | Settings, unpair |
| `pubspec.yaml` | Dependencies |
| `android/app/build.gradle.kts` | App-level build config |
| `android/build.gradle.kts` | Root build config (compileSdk fix) |

---

## Git Info

- **Repository:** `https://github.com/Dolan001/ASL_APP.git`
- **Branch:** `main`
- **Commits:** 2
  - `2e27541` — Initial commit (160 files)
  - `8b3075b` — Update .gitignore for all Flutter platforms

---

*Last updated: Per-device secret architecture complete. Batch APP_SECRET removed. Base MAC fix applied. Production APK tested on Samsung Galaxy S10e. iOS build next.*
