#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."
command -v flutter >/dev/null 2>&1 || { echo 'Flutter не найден в PATH.' >&2; exit 1; }
if [[ ! -f linux/CMakeLists.txt || ! -f android/app/src/main/AndroidManifest.xml ]]; then
  bash scripts/prepare-platforms.sh
fi
dart format lib test
flutter pub get
flutter analyze
flutter test
flutter build apk --release
flutter build linux --release
printf '\nСборка завершена.\nAPK: build/app/outputs/flutter-apk/app-release.apk\nLinux: build/linux/x64/release/bundle/\n'
