# ASL Controller — Flutter App Documentation

## Overview

Commercial Flutter application for controlling the ASL (Advanced Security Lock) ESP32 device via Bluetooth Low Energy (BLE). The app provides QR-based device pairing, per-device challenge-response authentication, auto-reconnect, and vehicle control.

**Current Status:** ✅ Production-ready APK built and tested on Samsung Galaxy S10e.

---

## Features

- 📱 **QR-Based Pairing** — Scan unique QR sticker on each device box
- 🔐 **Per-Device Authentication** — Each device has unique secret; no shared batch secret
- 🔄 **Auto-Reconnect** — Automatically scans and reconnects when ignition turns on
- 🚨 **Alarm Control** — Arm/disarm alarm, trigger panic
- 🔌 **Ignition Control** — Enable/disable ignition relay after authentication
- ☁️ **100% Offline** — No cloud backend; all communication is local BLE

---

## System Architecture

```
┌─────────────────────────────────────┐
│         Flutter App                 │
│  ┌─────────────────────────────┐    │
│  │ BLE Service                 │    │
│  │ (flutter_blue_plus)         │    │
│  │  • Scan / Connect / Notify   │    │
│  │  • Auto-reconnect timer      │    │
│  │  • Challenge-response auth   │    │
│  └─────────────────────────────┘    │
│  ┌─────────────────────────────┐    │
│  │ Dual Storage                │    │
│  │  • FlutterSecureStorage     │    │
│  │  • SharedPreferences        │    │
│  └─────────────────────────────┘    │
│  ┌─────────────────────────────┐    │
│  │ QR Scanner                │    │
│  │ (mobile_scanner)           │    │
│  └─────────────────────────────┘    │
│  ┌─────────────────────────────┐    │
│  │ WorkManager               │    │
│  │ (background wake-up)       │    │
│  └─────────────────────────────┘    │
└─────────────────────────────────────┘
                  │
                  │ BLE
                  ▼
┌─────────────────────────────────────┐
│      ASL Device (ESP32)             │
│  ┌─────────────────────────────┐    │
│  │ BLE Server                  │    │
│  │  • UART-over-BLE Service   │    │
│  │  • TX/RX Characteristics     │    │
│  └─────────────────────────────┘    │
│  ┌─────────────────────────────┐    │
│  │ Per-Device Secrets          │    │
│  │  • DEVICE_SECRET (unique)  │    │
│  │  • DEVICE_ID (unique)       │    │
│  └─────────────────────────────┘    │
└─────────────────────────────────────┘
```

---

## QR Code Format

Each device has a unique QR sticker:

```
ASL://<MAC_ADDRESS>/<DEVICE_SECRET>/<DEVICE_ID>
```

**Example:**
```
ASL://68:25:DD:31:FA:48/ASL-DEV-a1b2c3d4e5f6/ASL-ID-12345678
```

**Parts:**
- `ASL://` — Protocol prefix
- `68:25:DD:31:FA:48` — Device base MAC address
- `ASL-DEV-a1b2c3d4e5f6` — Per-device secret (for challenge-response hash)
- `ASL-ID-12345678` — Per-device ID (for exact-match CHECK)

---

## Authentication Flow

### First-Time Pairing
1. Open app → tap **Scan QR Code**
2. Scan device QR sticker
3. App saves MAC + deviceSecret + deviceId to dual storage
4. App auto-connects to ASL device
5. App sends `CHECK:deviceId:deviceSecret` → ESP32 verifies → `CHECK_OK`
6. User taps **Token** button
7. App sends `CHALLENGE` → receives nonce
8. App computes `SHA256(nonce + deviceSecret)` → sends `RESPONSE`
9. ESP32 verifies → `AUTH_OK`

### Normal Use (Auto-Reconnect)
1. App shows "Paired to ASL" with auto-scan spinner
2. Ignition ON → ESP32 advertises → app auto-connects
3. App auto-sends CHECK → `CHECK_OK`
4. User taps **Token** → challenge-response → `AUTH_OK`
5. Ignition relay enabled

---

## UI Screens

### Control Panel (Main Screen)

**Unpaired State:**
- Shows "Welcome to ASL Controller"
- **Scan QR Code** button prominently displayed
- No auto-scanning (not paired yet)

**Paired State (Disconnected):**
- Shows "Paired to ASL" + MAC address
- Auto-scan spinner: "Scanning for ASL..."
- **SEARCH MANUALLY** button

**Connected + Not Authenticated:**
- Shows "Connected" + "Unauthorized"
- **Token** button (must tap to authenticate)
- Authentication required warning

**Connected + Authenticated:**
- Shows "Connected" + "Authenticated"
- Control buttons: **Token**, **Set Token**, **Reset**, **Alarm ON**, **Alarm OFF**
- Terminal log output

### Settings Screen
- Paired device info
- **Scan New QR Code** button
- **Unpair All Devices** button (red, danger zone)
- Unpair confirmation dialog
- Returns to welcome page after unpair

### QR Scanner Screen
- Full-screen camera view
- Scans QR codes in `ASL://MAC/SECRET/ID` format
- Generic success message (no raw string exposure)
- Auto-parses and saves to dual storage

---

## Key Services

### BLEService
- BLE scan, connect, disconnect
- Auto-reconnect timer (5s periodic, 1s initial delay)
- Per-device challenge-response authentication
- Exact-match CHECK protocol
- Memory cache for session data

### DualStorageService
- **Primary:** FlutterSecureStorage (encrypted)
- **Backup:** SharedPreferences (reliable fallback)
- **Keys per MAC:**
  - `asl_device_<mac>` — secret
  - `asl_backup_<mac>` — secret backup
  - `asl_deviceid_<mac>` — deviceId
  - `asl_backupid_<mac>` — deviceId backup

### CryptoService
- Computes `SHA256(nonce + deviceSecret)`
- Returns 64-character hex string
- Per-device secret passed as parameter

### BackgroundService
- WorkManager periodic task (15 minutes minimum)
- Sets `asl_should_reconnect` flag
- Does NOT scan BLE in background (Android 10+ restriction)
- Serves as wake-up signal only

---

## Dependencies

| Package | Version | Purpose |
|---------|---------|---------|
| `flutter_blue_plus` | ^1.36.8 | BLE scan, connect, read/write/notify |
| `crypto` | ^3.0.6 | SHA256 hash computation |
| `flutter_secure_storage` | ^9.2.4 | Encrypted secret storage (primary) |
| `shared_preferences` | ^2.2.2 | Unencrypted secret storage (backup) |
| `workmanager` | ^0.5.2 | Background periodic wake-up |
| `permission_handler` | ^11.4.0 | BLE, location, camera permissions |
| `mobile_scanner` | ^3.5.7 | QR code scanning |

---

## Build & Deploy

```bash
cd SSL-APP/ssl_controller/
flutter clean
flutter build apk --release
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

**APK Size:** ~84.9MB (includes Flutter engine + dependencies)

---

## Git Repository

- **URL:** `https://github.com/Dolan001/ASL_APP.git`
- **Branch:** `main`

---

*Document version: 1.0 — Per-Device Secret Architecture*
