#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."
command -v flutter >/dev/null 2>&1 || { echo 'Flutter не найден в PATH.' >&2; exit 1; }
command -v tar >/dev/null 2>&1 || { echo 'tar не найден.' >&2; exit 1; }

flutter pub get
dart format lib test
flutter analyze
flutter test
flutter build linux --release

BUNDLE="build/linux/x64/release/bundle"
DIST="dist"
mkdir -p "$BUNDLE/share/applications" "$BUNDLE/share/icons/hicolor/512x512/apps" "$DIST"
install -m 0644 linux/runner/com.blackhydra.black_hydra.desktop "$BUNDLE/share/applications/com.blackhydra.black_hydra.desktop"
install -m 0644 linux/runner/com.blackhydra.black_hydra.capture.desktop "$BUNDLE/share/applications/com.blackhydra.black_hydra.capture.desktop"
if [[ -f platform_templates/linux/black_hydra.png ]]; then
  install -m 0644 platform_templates/linux/black_hydra.png "$BUNDLE/share/icons/hicolor/512x512/apps/com.blackhydra.black_hydra.png"
fi

tar -czf "$DIST/black-hydra-linux-x64.tar.gz" -C build/linux/x64/release bundle
printf '\nLinux bundle: %s/%s\n' "$PWD" "$DIST/black-hydra-linux-x64.tar.gz"
printf 'Установить с корректным разрешением KWin ScreenShot2: scripts/install-linux-user.sh "%s/%s"\n' "$PWD" "$BUNDLE"
