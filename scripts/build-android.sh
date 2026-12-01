#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."
command -v flutter >/dev/null 2>&1 || { echo 'Flutter не найден в PATH.' >&2; exit 1; }
flutter pub get
dart format lib test
flutter analyze
flutter test
flutter build apk --release
printf '\nAPK: %s\n' "$PWD/build/app/outputs/flutter-apk/app-release.apk"
