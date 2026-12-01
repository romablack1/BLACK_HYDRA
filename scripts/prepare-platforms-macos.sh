#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Этот скрипт нужно запускать на macOS." >&2
  exit 1
fi
command -v flutter >/dev/null 2>&1 || { echo "Flutter не найден в PATH." >&2; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "Xcode command line tools не найдены. Установи Xcode и выполни xcode-select --install." >&2; exit 1; }

bash scripts/prepare-platforms.sh

mkdir -p macos/Runner
cp platform_templates/macos/Runner/DebugProfile.entitlements macos/Runner/DebugProfile.entitlements
cp platform_templates/macos/Runner/Release.entitlements macos/Runner/Release.entitlements

INFO_PLIST="macos/Runner/Info.plist"
if [[ ! -f "$INFO_PLIST" ]]; then
  echo "Flutter не создал $INFO_PLIST." >&2
  exit 1
fi
PLIST_BUDDY="/usr/libexec/PlistBuddy"
DESCRIPTION='BLACK HYDRA uses Automation to send keyboard and mouse shortcuts to your Mac when you explicitly request remote control.'
if ! "$PLIST_BUDDY" -c "Set :NSAppleEventsUsageDescription \"$DESCRIPTION\"" "$INFO_PLIST" 2>/dev/null; then
  "$PLIST_BUDDY" -c "Add :NSAppleEventsUsageDescription string \"$DESCRIPTION\"" "$INFO_PLIST"
fi

ICON_TEMPLATE="platform_templates/macos/Runner/Assets.xcassets/AppIcon.appiconset"
if [[ -d "$ICON_TEMPLATE" ]]; then
  mkdir -p macos/Runner/Assets.xcassets/AppIcon.appiconset
  cp "$ICON_TEMPLATE"/* macos/Runner/Assets.xcassets/AppIcon.appiconset/
fi

printf '\nmacOS runner prepared. Network client/server entitlements, app icon and Apple Events usage text installed.\n'
