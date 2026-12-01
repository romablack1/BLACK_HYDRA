#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Сборка iOS возможна только на macOS с Xcode." >&2
  exit 1
fi
command -v flutter >/dev/null 2>&1 || { echo "Flutter не найден в PATH." >&2; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "Xcode не найден." >&2; exit 1; }
command -v zip >/dev/null 2>&1 || { echo "zip не найден." >&2; exit 1; }

bash scripts/prepare-platforms.sh

flutter pub get
flutter analyze
flutter test
flutter build ios --release --no-codesign

APP_PATH="build/ios/iphoneos/Runner.app"
[[ -d "$APP_PATH" ]] || { echo "Flutter не создал $APP_PATH" >&2; exit 1; }

OUT_DIR="build/ios/unsigned_ipa"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/Payload"
/usr/bin/ditto "$APP_PATH" "$OUT_DIR/Payload/Runner.app"

IPA_PATH="$PWD/build/ios/BLACK_HYDRA_1.2.2_unsigned.ipa"
rm -f "$IPA_PATH"
(
  cd "$OUT_DIR"
  zip -qry "$IPA_PATH" Payload
)

printf '\nUnsigned IPA created: %s\n' "$IPA_PATH"
printf 'Note: this IPA is not signed. TrollStore installation is possible only on compatible iOS/device versions. AltStore/Sideloadly generally sign the app using an Apple ID; a paid $99 membership is not required for personal sideloading, but free signing has provisioning limits.\n'
