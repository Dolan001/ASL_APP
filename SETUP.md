# SSL Controller App — Setup Guide

## 1. Install Flutter SDK (Mac M1)

```bash
# Download stable Flutter
mkdir ~/flutter_install
cd ~/flutter_install
curl -o flutter_macos_arm64.zip \
  https://storage.googleapis.com/flutter_infra_release/releases/stable/macos/flutter_macos_arm64-stable.zip
unzip flutter_macos_arm64.zip

# Add to PATH (add to ~/.zshrc to persist)
export PATH="$HOME/flutter_install/flutter/bin:$PATH"

# Verify
flutter doctor
```

If `flutter doctor` reports missing Android toolchain:
- Install Android Studio
- Run `flutter config --android-sdk /path/to/android/sdk`
- Accept licenses: `flutter doctor --android-licenses`

For iOS:
- Install Xcode from App Store
- Run `sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer`
- Run `sudo xcodebuild -runFirstLaunch`

## 2. Generate & Configure the Project

```bash
cd /Users/dolanbairagi/Documents/PlatformIO/Projects/ASL-APP
zsh setup_app.sh
```

This will:
1. Run `flutter create ssl_controller`
2. Copy all Dart source files into `lib/`
3. Copy `pubspec.yaml`
4. Patch AndroidManifest.xml with BLE permissions
5. Patch Info.plist with BLE permissions

## 3. Install Dependencies

```bash
cd ssl_controller
flutter pub get
```

## 4. Build & Install

**Android:**
```bash
flutter build apk --release
```
APK will be at `build/app/outputs/flutter-apk/app-release.apk`

**iOS:**
```bash
flutter build ios --release
```
Requires a provisioning profile (Apple Developer account).

## 5. First-Time App Setup

1. Open the app on your phone
2. Go to **Settings** (gear icon)
3. Enter your **Device Name** (default: `SSL`)
4. Enter your **Secret Token** (must match the ESP32 firmware token, min 8 chars)
5. Save

## 6. ESP32 Firmware Update

The ESP32 must be updated to support challenge-response authentication.

In `src/main.cpp`, replace the existing `token:` handler with:

```cpp
// --- Challenge-Response Authentication (NO BLE BONDING) ---
// Add these globals:
String authNonce = "";
bool clientAuthenticated = false;
unsigned long lastAuthAttempt = 0;

// In your BLE characteristic callback:
if (command.startsWith("CHALLENGE")) {
  authNonce = String(random(0xffffff));
  sendResponse("CHALLENGE:" + authNonce);
  clientAuthenticated = false;
}
else if (command.startsWith("RESPONSE:")) {
  String receivedHash = command.substring(9);
  String expectedHash = sha256(authNonce + String(token));
  if (receivedHash == expectedHash) {
    clientAuthenticated = true;
    sendResponse("AUTH_OK");
  } else {
    sendResponse("AUTH_FAIL");
    if (systemArmed) startAlarm(ALARM_AUTH);
  }
}
else if (command.startsWith("token:")) {
  // Legacy fallback — reject or remove entirely
  sendResponse("AUTH_FAIL");
}
```

Also remove or comment out **all** `BLESecurity`, `setStaticPIN`, and bonding code.

## File Overview

| File | Purpose |
|------|---------|
| `lib/main.dart` | App entry point, permission requests, WorkManager init |
| `lib/models/device_state.dart` | State model: connected, armed, alarm, status |
| `lib/services/ble_service.dart` | BLE scan, connect, challenge-response auth, notifications |
| `lib/services/crypto_service.dart` | SHA256(nonce + token) computation |
| `lib/services/secure_storage_service.dart` | Token & device name in Android Keystore / iOS Keychain |
| `lib/services/background_service.dart` | WorkManager periodic task to auto-connect |
| `lib/screens/control_panel_screen.dart` | Main UI: status, arm/disarm/status/panic buttons |
| `lib/screens/settings_screen.dart` | Token & device name input, secure storage |

## Troubleshooting

| Issue | Fix |
|-------|-----|
| "Flutter not found" | Add `flutter/bin` to PATH |
| BLE scan finds nothing | Check location permission + GPS enabled |
| Auth always fails | Ensure token matches exactly (case-sensitive) |
| Background task not firing | Android Battery Optimization may block it |
| iOS build fails | Check signing team in Xcode |

