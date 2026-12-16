#!/bin/zsh

# ============================================================
# SSL Controller Flutter App Setup Script
# ============================================================
# This script merges our custom source files into a freshly
# generated Flutter project.
#
# Prerequisites:
#   1. Flutter SDK installed and in PATH
#   2. Run this script from /Users/dolanbairagi/Documents/PlatformIO/Projects/ASL-APP/
#
# Usage:
#   cd ASL-APP
#   zsh setup_app.sh
# ============================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SOURCE_DIR="$SCRIPT_DIR/app_source"
PROJECT_DIR="$SCRIPT_DIR/ssl_controller"

echo "[1/5] Generating Flutter project..."
if [ -d "$PROJECT_DIR" ]; then
  echo "Project already exists. Remove it first if you want a clean setup."
  exit 1
fi

flutter create ssl_controller

echo "[2/5] Copying Dart source files..."
cp -R "$SOURCE_DIR/lib/" "$PROJECT_DIR/lib/"

echo "[3/5] Copying pubspec.yaml..."
cp "$SOURCE_DIR/pubspec.yaml" "$PROJECT_DIR/pubspec.yaml"

echo "[4/5] Patching Android permissions..."
MANIFEST="$PROJECT_DIR/android/app/src/main/AndroidManifest.xml"
# Insert permissions before <application>
sed -i '' '/<application/{ 
  r '"$SOURCE_DIR/android_permissions_snippet.xml"'
  d
}' "$MANIFEST"

echo "[5/5] Patching iOS permissions..."
PLIST="$PROJECT_DIR/ios/Runner/Info.plist"
# Insert before </dict>
sed -i '' '/<\/dict>/{ 
  r '"$SOURCE_DIR/ios_permissions_snippet.plist"'
  d
}' "$PLIST"

echo "Done! Next steps:"
echo "  cd ssl_controller"
echo "  flutter pub get"
echo "  flutter build apk --release"
echo "  # Or for iOS: flutter build ios --release"
