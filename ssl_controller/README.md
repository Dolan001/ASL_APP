# ASL Controller

Start with the [repository README](../README.md) for the current build,
pairing, settings, and troubleshooting guide.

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
Android app name is ASL Controller. Run these commands from this Flutter
project directory.
The launcher icon is the ASL lock monogram in navy and teal; the source art is
in `../branding/`.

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

With **Allow automatic connection** on, the app reconnects while open.
Background reconnect is **off by default**;
the user can enable it from **Settings → Background reconnect** after reading
the confirmation. When enabled, an Android foreground service reconnects and
authenticates while the UI is closed. It shows an ongoing notification and
does not reopen the UI. It briefly says **Preparing to reconnect** after the
app goes Home, then scans and authenticates. Reopening the app releases that
background link, briefly shows **Switching connection to app...**, and
authenticates a new visible-app connection. Turning
background reconnect off stops the service. The app offers manual search,
Authenticate, Reboot, Alarm ON/OFF, and **Clear Saved Pairings**. Settings
shows one **Current Device**; older saved credentials are cleared by that
action. Reboot keeps the board pairing, and clearing phone credentials does
not clear the ESP32 until its physical GPIO reset.
The control panel shows Authenticate only before authentication. After it
succeeds, it shows Reboot and Alarm ON/OFF instead.
Four different tones identify pairing, unpairing, authenticated connection,
and authenticated link loss. They also play in the opted-in background service
and use the phone's media volume. Routine foreground-service notification
updates are silent.
The current debug APK is for bench use; release signing is not configured.

The old QR format containing a shared secret is rejected. A public-key QR
alone cannot authenticate. A nearby active attacker could still race for
enrollment during the physical window, and radio jamming or live relay remain
possible. See [app documentation](../PROJECT_DOCUMENTATION.md),
[pairing protocol](../../ASL/PAIRING_V1.md), and
[pairing risks](../../ASL/PAIRING_SECURITY_RISKS.md).
