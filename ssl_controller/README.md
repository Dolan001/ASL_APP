# ASL Controller

Flutter controller for the ASL ESP32 firmware. The app uses a public-key QR
for first pairing, then authenticates each BLE session and encrypts commands
with the protocol-v3 channel. The Pixel 7 and bench ESP32 completed first
pairing, authentication, reconnect, app restart, and board reboot/reconnect.
Vehicle and hostile-radio testing remain open.

## Build and install

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --debug --target-platform android-arm64
adb devices
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

The APK package name remains `com.example.ssl_controller`; its displayed
Android app name is ASL. Run these commands from this Flutter project directory.

## Pair a newly flashed ESP32

1. Stop the firmware serial monitor before uploading the firmware. Uploading
   generates the matching QR under `ASL/qr_codes/`.
2. In the app, remove any old pairing and scan the new public-key QR.
3. With ignition input low, connect ESP32 GPIO 13 to GPIO 14 for five seconds,
   then remove the wire. The pairing window lasts 90 seconds.
4. Connect to ASL in the app. It sends a new secret inside an
   AES-256-GCM encrypted pairing envelope. The ESP32 stores it, and the app
   verifies the receipt before starting normal authentication. Wait for
   **Authenticated**. Scanning a QR by itself only saves public identity.

The app reconnects while open, offers manual search, Authenticate, Reboot,
Alarm ON/OFF, and phone-side unpair. Reboot keeps the board pairing; unpair
removes only the phone copy until the physical GPIO reset clears the ESP32.
The current debug APK is for bench use; release signing is not configured.

The old QR format containing a shared secret is rejected. A public-key QR
alone cannot authenticate. A nearby active attacker could still race for
enrollment during the physical window, and radio jamming or live relay remain
possible. See [app documentation](../PROJECT_DOCUMENTATION.md),
[pairing protocol](../../ASL/PAIRING_V1.md), and
[pairing risks](../../ASL/PAIRING_SECURITY_RISKS.md).
