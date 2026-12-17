# Android APK Build Troubleshooting

This document records the APK build problem encountered on August 5, 2026,
and the recovery procedure that successfully built and installed the app.

## Project and Tool Paths

- Flutter project:
  `/Users/dolanbairagi/Documents/PlatformIO/Projects/ASL-APP/ssl_controller`
- Flutter:
  `/Users/dolanbairagi/develop/flutter/bin/flutter`
- Dart:
  `/Users/dolanbairagi/develop/flutter/bin/dart`
- Required Java:
  `/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home`
- Android Debug Bridge:
  `/Users/dolanbairagi/Library/Android/sdk/platform-tools/adb`

Use Java 17 for Android builds. Java 26 is also installed on this machine, but
it should not be used for this project.

## Failure Seen

The build remained at:

```text
Running Gradle task 'assembleDebug'...
```

for approximately nine minutes and then failed during APK packaging:

```text
Execution failed for task ':app:packageDebug'.
> A failure occurred while executing
  com.android.build.gradle.tasks.PackageAndroidArtifact$IncrementalSplitterRunnable
  > java.io.IOException: Operation timed out
```

This was not a Dart, Flutter, Kotlin, or application source error. Static
analysis and tests had already passed. The timeout happened while Gradle was
packaging the Android artifact.

Old Gradle daemons were also present, including a Java 17 daemon that had been
running for more than an hour. Reusing the stale build state contributed to an
unreliable packaging run.

## Confirmed Solution

Run these commands from the Flutter project directory:

```bash
cd /Users/dolanbairagi/Documents/PlatformIO/Projects/ASL-APP/ssl_controller
```

### 1. Stop Gradle daemons

```bash
cd android
JAVA_HOME=/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home \
  ./gradlew --stop
cd ..
```

### 2. Remove generated build state

```bash
JAVA_HOME=/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home \
  /Users/dolanbairagi/develop/flutter/bin/flutter clean
```

`flutter clean` removes generated build artifacts. It does not remove
application source code.

### 3. Restore package metadata

```bash
/Users/dolanbairagi/develop/flutter/bin/flutter pub get
```

### 4. Validate the project

```bash
/Users/dolanbairagi/develop/flutter/bin/flutter analyze
/Users/dolanbairagi/develop/flutter/bin/flutter test
```

Expected results:

```text
No issues found!
All tests passed!
```

### 5. Build without reusing a Gradle daemon

```bash
JAVA_HOME=/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home \
GRADLE_OPTS=-Dorg.gradle.daemon=false \
  /Users/dolanbairagi/develop/flutter/bin/flutter build apk \
  --debug \
  --target-platform android-arm64
```

The successful retry completed with:

```text
Built build/app/outputs/flutter-apk/app-debug.apk
```

## Install on the Connected Pixel 7

Confirm that the phone is visible:

```bash
/Users/dolanbairagi/Library/Android/sdk/platform-tools/adb devices
```

Update-install the APK while preserving existing app data:

```bash
/Users/dolanbairagi/Library/Android/sdk/platform-tools/adb \
  install -r build/app/outputs/flutter-apk/app-debug.apk
```

If `adb devices` shows more than one device, insert `-s <device-serial>` after
`adb` in the install and launch commands.

Expected result:

```text
Performing Streamed Install
Success
```

Launch the installed app:

```bash
/Users/dolanbairagi/Library/Android/sdk/platform-tools/adb \
  shell monkey \
  -p com.example.ssl_controller \
  -c android.intent.category.LAUNCHER \
  1
```

## Warnings That Do Not Cause This Failure

The build currently warns that these plugins still apply the Kotlin Gradle
Plugin instead of using Kotlin's newer built-in Gradle support:

- `flutter_foreground_task`
- `mobile_scanner`
- `workmanager_android`

This is a future compatibility warning. It did not cause the packaging timeout
and did not prevent the APK from building.

Flutter may also report that newer dependency versions exist. Do not perform a
bulk dependency upgrade merely to address this packaging timeout.

## Quick Recovery Checklist

If `assembleDebug` stalls or `:app:packageDebug` reports
`java.io.IOException: Operation timed out`:

1. Confirm that Java 17 is selected.
2. Stop Gradle daemons.
3. Run `flutter clean`.
4. Run `flutter pub get`.
5. Run analysis and tests.
6. Rebuild with `GRADLE_OPTS=-Dorg.gradle.daemon=false`.
7. Install with `adb install -r`.

Do not repeatedly restart the same stale build without cleaning its generated
state.
