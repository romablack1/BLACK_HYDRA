#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."
command -v flutter >/dev/null 2>&1 || { echo "Flutter не найден в PATH." >&2; exit 1; }

# Protect the authored Dart project while Flutter generates native runner templates.
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
cp pubspec.yaml "$TMP_DIR/pubspec.yaml"
cp lib/main.dart "$TMP_DIR/main.dart"

PLATFORMS="android,windows,linux,macos"
if [[ "$(uname -s)" == "Darwin" ]]; then
  PLATFORMS="$PLATFORMS,ios"
fi
flutter create --no-pub --platforms="$PLATFORMS" --org com.blackhydra --project-name black_hydra .

cp "$TMP_DIR/pubspec.yaml" pubspec.yaml
cp "$TMP_DIR/main.dart" lib/main.dart
mkdir -p android/app/src/main/kotlin/com/blackhydra/black_hydra android/app/src/debug
cp platform_templates/android/app/src/main/AndroidManifest.xml android/app/src/main/AndroidManifest.xml
cp platform_templates/android/app/src/debug/AndroidManifest.xml android/app/src/debug/AndroidManifest.xml
cp platform_templates/android/app/src/main/kotlin/com/blackhydra/black_hydra/MainActivity.kt android/app/src/main/kotlin/com/blackhydra/black_hydra/MainActivity.kt
cp platform_templates/android/app/src/main/kotlin/com/blackhydra/black_hydra/HydraAccessibilityService.kt android/app/src/main/kotlin/com/blackhydra/black_hydra/HydraAccessibilityService.kt
cp platform_templates/android/app/src/main/kotlin/com/blackhydra/black_hydra/ScreenCaptureService.kt android/app/src/main/kotlin/com/blackhydra/black_hydra/ScreenCaptureService.kt
mkdir -p android/app/src/main/res/xml android/app/src/main/res/values
cp platform_templates/android/app/src/main/res/xml/hydra_accessibility_service.xml android/app/src/main/res/xml/hydra_accessibility_service.xml
cp platform_templates/android/app/src/main/res/values/hydra_strings.xml android/app/src/main/res/values/hydra_strings.xml
for density in mdpi hdpi xhdpi xxhdpi xxxhdpi; do
  mkdir -p "android/app/src/main/res/mipmap-${density}"
  cp "platform_templates/android/app/src/main/res/mipmap-${density}/ic_launcher.png" "android/app/src/main/res/mipmap-${density}/ic_launcher.png"
done
# Avoid Flutter's generic adaptive icon replacing the supplied branded PNG icon.
rm -f android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml
rm -f android/app/src/main/res/mipmap-anydpi-v26/ic_launcher_round.xml
mkdir -p windows/runner/resources
cp platform_templates/windows_app_icon.ico windows/runner/resources/app_icon.ico

if [[ -f android/app/build.gradle.kts ]]; then
  if [[ "$(uname -s)" == Darwin ]]; then
    sed -i '' -E 's/minSdk[[:space:]]*=[^[:cntrl:]]*/minSdk = 24/; s/targetSdk[[:space:]]*=[^[:cntrl:]]*/targetSdk = 35/' android/app/build.gradle.kts
  else
    sed -i -E 's/minSdk[[:space:]]*=[^[:cntrl:]]*/minSdk = 24/; s/targetSdk[[:space:]]*=[^[:cntrl:]]*/targetSdk = 35/' android/app/build.gradle.kts
  fi
elif [[ -f android/app/build.gradle ]]; then
  if [[ "$(uname -s)" == Darwin ]]; then
    sed -i '' -E 's/minSdkVersion[[:space:]]+[^[:cntrl:]]*/minSdkVersion 24/; s/targetSdkVersion[[:space:]]+[^[:cntrl:]]*/targetSdkVersion 35/' android/app/build.gradle
  else
    sed -i -E 's/minSdkVersion[[:space:]]+[^[:cntrl:]]*/minSdkVersion 24/; s/targetSdkVersion[[:space:]]+[^[:cntrl:]]*/targetSdkVersion 35/' android/app/build.gradle
  fi
fi

# Preserve the macOS App Sandbox permissions required by the embedded HTTP/WebSocket host.
if [[ -d macos/Runner ]]; then
  cp platform_templates/macos/Runner/DebugProfile.entitlements macos/Runner/DebugProfile.entitlements
  cp platform_templates/macos/Runner/Release.entitlements macos/Runner/Release.entitlements
fi

flutter pub get
if [[ -f android/app/build.gradle.kts ]]; then
  grep -Eq 'minSdk[[:space:]]*=[[:space:]]*24' android/app/build.gradle.kts || { echo 'Не удалось подтвердить minSdk=24' >&2; exit 1; }
  grep -Eq 'targetSdk[[:space:]]*=[[:space:]]*35' android/app/build.gradle.kts || { echo 'Не удалось подтвердить targetSdk=35' >&2; exit 1; }
elif [[ -f android/app/build.gradle ]]; then
  grep -Eq 'minSdkVersion[[:space:]]+24' android/app/build.gradle || { echo 'Не удалось подтвердить minSdkVersion 24' >&2; exit 1; }
  grep -Eq 'targetSdkVersion[[:space:]]+35' android/app/build.gradle || { echo 'Не удалось подтвердить targetSdkVersion 35' >&2; exit 1; }
fi
if [[ "$(uname -s)" == "Darwin" ]]; then
  bash scripts/prepare-platforms-ios.sh
fi
printf '\nПлатформы Android, Windows, Linux, macOS и (на Mac) iOS подготовлены; minSdk=24, targetSdk=35 проверены.\n' 
