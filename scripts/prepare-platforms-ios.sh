#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Подготовка iOS Runner выполняется на macOS с Xcode." >&2
  exit 1
fi
command -v flutter >/dev/null 2>&1 || { echo "Flutter не найден в PATH." >&2; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "Xcode не найден." >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 не найден." >&2; exit 1; }

if [[ ! -d ios/Runner.xcodeproj ]]; then
  echo "iOS Runner не найден. Запускаю генерацию всех платформ."
  bash scripts/prepare-platforms.sh
fi

mkdir -p ios/Runner
cp platform_templates/ios/Runner/AppDelegate.swift ios/Runner/AppDelegate.swift
INFO_PLIST="ios/Runner/Info.plist"
[[ -f "$INFO_PLIST" ]] || { echo "Не найден $INFO_PLIST" >&2; exit 1; }

python3 - "$INFO_PLIST" <<'PLISTPY'
import plistlib, sys
from pathlib import Path
p = Path(sys.argv[1])
with p.open('rb') as f:
    data = plistlib.load(f)
data['CFBundleDisplayName'] = 'BLACK HYDRA'
data['NSLocalNetworkUsageDescription'] = (
    'BLACK HYDRA uses your local network to connect to your own computers and, '
    'when explicitly enabled on a compatible jailbroken device, to provide a local host node.'
)
data['NSBonjourServices'] = ['_http._tcp', '_rfb._tcp', '_ssh._tcp']
ats = dict(data.get('NSAppTransportSecurity', {}))
ats['NSAllowsLocalNetworking'] = True
data['NSAppTransportSecurity'] = ats
with p.open('wb') as f:
    plistlib.dump(data, f, sort_keys=False)
PLISTPY

PODFILE="ios/Podfile"
if [[ -f "$PODFILE" ]]; then
  python3 - "$PODFILE" <<'PODPY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
lines = p.read_text().splitlines()
inserted = False
for i, line in enumerate(lines):
    stripped = line.strip()
    if stripped.startswith('# platform :ios,') or stripped.startswith('platform :ios,'):
        lines[i] = "platform :ios, '13.0'"
        inserted = True
        break
if not inserted:
    lines.insert(0, "platform :ios, '13.0'")
p.write_text('\n'.join(lines) + '\n')
PODPY
fi

PROJECT_FILE="ios/Runner.xcodeproj/project.pbxproj"
if [[ -f "$PROJECT_FILE" ]]; then
  sed -i '' -E 's/IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+;/IPHONEOS_DEPLOYMENT_TARGET = 13.0;/g' "$PROJECT_FILE"
fi

ICON_TEMPLATE="platform_templates/ios/Runner/Assets.xcassets/AppIcon.appiconset"
if [[ -d "$ICON_TEMPLATE" ]]; then
  mkdir -p ios/Runner/Assets.xcassets/AppIcon.appiconset
  cp "$ICON_TEMPLATE/Contents.json" "$ICON_TEMPLATE/AppIcon.png" ios/Runner/Assets.xcassets/AppIcon.appiconset/
fi

/usr/libexec/PlistBuddy -c 'Print :NSLocalNetworkUsageDescription' "$INFO_PLIST" >/dev/null
/usr/libexec/PlistBuddy -c 'Print :NSBonjourServices:0' "$INFO_PLIST" >/dev/null
printf '\niOS Runner prepared: MethodChannel, local-network privacy keys, Bonjour service types and iOS 13 deployment target.\n'
