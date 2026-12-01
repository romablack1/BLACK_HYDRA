#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "macOS release build can only be produced on a Mac with Xcode." >&2
  exit 1
fi
command -v flutter >/dev/null 2>&1 || { echo "Flutter не найден в PATH." >&2; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "Xcode не найден. Установи Xcode и запусти xcode-select --switch /Applications/Xcode.app/Contents/Developer." >&2; exit 1; }

if [[ ! -d macos/Runner.xcodeproj || \
      ! -f macos/Runner/Release.entitlements || \
      ! -f macos/Runner/Info.plist || \
      ! -f macos/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json ]]; then
  bash scripts/prepare-platforms-macos.sh
fi

# The macOS runner must retain incoming-connection permission in Release.
/usr/libexec/PlistBuddy -c 'Print :com.apple.security.network.server' macos/Runner/Release.entitlements >/dev/null
/usr/libexec/PlistBuddy -c 'Print :com.apple.security.network.client' macos/Runner/Release.entitlements >/dev/null
/usr/libexec/PlistBuddy -c 'Print :NSAppleEventsUsageDescription' macos/Runner/Info.plist >/dev/null

 dart format lib test
 flutter pub get
 flutter analyze
 flutter test
 flutter build macos --release

printf '\nRelease bundle: build/macos/Build/Products/Release/Runner.app\n'
