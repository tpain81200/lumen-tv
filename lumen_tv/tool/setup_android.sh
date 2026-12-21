#!/usr/bin/env bash
# Generates the android/ folder and applies the Android TV manifest + banner.
set -euo pipefail
cd "$(dirname "$0")/.."

flutter create --platforms=android --org com.lumentv --project-name lumen_tv .
cp tool/android/AndroidManifest.xml android/app/src/main/AndroidManifest.xml
mkdir -p android/app/src/main/res/drawable
cp tool/android/tv_banner.xml android/app/src/main/res/drawable/tv_banner.xml
# flutter create adds a counter-app test we don't use.
rm -f test/widget_test.dart
flutter pub get
echo "Android project ready. Build with: flutter build apk --release"
