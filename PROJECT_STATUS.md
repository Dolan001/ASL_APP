# ASL Controller — Current Project Status

Last updated: 2026-12-18

## Integration result

The ARM64 debug APK was installed on the Pixel 7 and completed public-key QR
first pairing with the bench ESP32. Protocol-v3 authentication, reconnect, app
restart, and board reboot/reconnect with the reset wire removed were observed.
The current app and firmware pairing changes are local, uncommitted work; a
later installation should be verified against its build before assuming it has
these features. This is a bench integration result, not a vehicle release.

## Implemented app features

- Public-key QR parser for `ASL://<BASE_MAC>/<DEVICE_ID>/<P256_PUBLIC_KEY_XY_HEX>`;
  the old secret-bearing format is rejected.
- First connection generates a phone secret, encrypts it to the board's QR
  public key with P-256 ECDH and AES-256-GCM, checks the board's HMAC receipt,
  and then authenticates using protocol v3.
- Pending secret recovery supports a lost receipt after the board has stored
  the new secret.
- Normal sessions use mutual HMAC-SHA256 proof and AES-256-GCM command and
  response envelopes with sequence checks.
- Secrets are kept in Flutter secure storage. Non-secret pairing metadata
  remains in SharedPreferences; older plaintext secret preferences migrate
  once and are deleted.
- The app filters BLE scans on ASL name and service UUID and discovers the
  exact GATT characteristics. It reconnects in the UI. Android background
  reconnect is off by default and requires explicit Settings confirmation.
  When enabled, a foreground service performs full authentication.
- The main screen offers QR capture, manual search/connect, Authenticate,
  Reboot, Alarm ON/OFF, status display, and a diagnostic terminal. Settings
  offers QR rescan and phone-side unpair. Authenticate is visible only before
  authentication; Reboot and alarm controls appear only after it succeeds.
- Four short bundled tones distinguish pairing, unpairing, successful
  authentication/connection, and an authenticated link disconnect. Background
  handoff is silent. Event tones use media volume; the background connection
  tone was observed playing on the Pixel 7.
- The opted-in background service keeps an ongoing low-priority notification
  and does not force the app UI open. Turning it off stops the service. Startup
  cancels an old WorkManager auto-connect task.
- Android's displayed label is `ASL Controller`. The package/application ID
  remains `com.example.ssl_controller`.
- The selected ASL lock monogram is installed as the launcher icon with navy
  and teal colors. The Flutter theme uses the same palette, and the Pixel 7
  app info screen showed the new icon and label.

See [PROJECT_DOCUMENTATION.md](PROJECT_DOCUMENTATION.md) for the full workflow,
storage, protocol, and build instructions.

## Build and install

From `ASL-APP/ssl_controller`:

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

If several phones are attached, add `-s <device-serial>` to the install
command. Android 16 KB native-library alignment was checked for the built APK,
but the installed debug build is not a production signing configuration.

## Current limits and next work

1. Resolve the first-enrollment race: the board currently accepts the first
   valid phone during the 90-second physical window.
2. Test fake QR, malformed pairing, lost receipt, relay, and jamming behavior
   with controlled adversarial equipment.
3. Create a release-signed, non-debuggable app. The Gradle release block still
   points to the debug signing key.
4. Test lost-phone revocation and phone-side secure-storage/backup behavior.
5. Complete vehicle electrical and safety testing with production-equivalent
   firmware and wiring; GPIO 25 remains a bench ignition source.
6. Field-test iOS separately if iOS support is required.
7. Test switch-off, swipe-away, screen-off, Bluetooth loss, and OS service-stop
   recovery on the Pixel 7. Default-off, Settings consent, opt-in, and
   Home-screen background authentication were verified on the updated APK.
   Pair/unpair tones were wired to their success paths but were not triggered
   on the paired bench device because that would reset its enrollment.

See [ASL pairing risks](../ASL/PAIRING_SECURITY_RISKS.md) and the
[production flash plan](../ASL/SECURE_PRODUCTION_FLASH.md). A copied public QR
alone cannot authenticate after pairing, but the risks above remain open.
