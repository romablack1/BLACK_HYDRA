$ErrorActionPreference = 'Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) { throw 'Flutter не найден в PATH.' }
if (-not (Test-Path 'android/app/src/main/AndroidManifest.xml')) { throw 'Сначала один раз запусти .\scripts\prepare-platforms.ps1' }
dart format lib test
if ($LASTEXITCODE -ne 0) { throw 'dart format завершился с ошибкой.' }
flutter pub get
if ($LASTEXITCODE -ne 0) { throw 'flutter pub get завершился с ошибкой.' }
flutter analyze
if ($LASTEXITCODE -ne 0) { throw 'flutter analyze обнаружил ошибки.' }
flutter test
if ($LASTEXITCODE -ne 0) { throw 'flutter test завершился с ошибкой.' }
flutter build apk --release
if ($LASTEXITCODE -ne 0) { throw 'Сборка APK завершилась с ошибкой.' }
Write-Host 'APK: build/app/outputs/flutter-apk/app-release.apk' -ForegroundColor Green
