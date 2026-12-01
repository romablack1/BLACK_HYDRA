$ErrorActionPreference = 'Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    throw 'Flutter не найден в PATH. Сначала установи Flutter и открой новый PowerShell.'
}

$needsPrepare = -not (Test-Path 'android/app/src/main/AndroidManifest.xml') -or
                -not (Test-Path 'android/app/src/main/kotlin/com/blackhydra/black_hydra/MainActivity.kt') -or
                -not (Test-Path 'android/app/src/main/kotlin/com/blackhydra/black_hydra/HydraAccessibilityService.kt') -or
                -not (Test-Path 'android/app/src/main/kotlin/com/blackhydra/black_hydra/ScreenCaptureService.kt') -or
                -not (Test-Path 'android/app/src/main/res/xml/hydra_accessibility_service.xml') -or
                -not (Test-Path 'windows/runner/CMakeLists.txt')
if ($needsPrepare) {
    Write-Host 'Генерирую стандартные Android/Windows/Linux runner-папки...' -ForegroundColor Cyan
    & '.\scripts\prepare-platforms.ps1'
    if ($LASTEXITCODE -ne 0) { throw 'Подготовка платформ завершилась с ошибкой.' }
}

Write-Host 'Форматирование Dart...' -ForegroundColor Cyan
dart format lib test
if ($LASTEXITCODE -ne 0) { throw 'dart format завершился с ошибкой.' }

Write-Host 'Получение зависимостей...' -ForegroundColor Cyan
flutter pub get
if ($LASTEXITCODE -ne 0) { throw 'flutter pub get завершился с ошибкой.' }

Write-Host 'Статический анализ...' -ForegroundColor Cyan
flutter analyze
if ($LASTEXITCODE -ne 0) { throw 'flutter analyze обнаружил ошибки.' }

Write-Host 'Тесты...' -ForegroundColor Cyan
flutter test
if ($LASTEXITCODE -ne 0) { throw 'flutter test завершился с ошибкой.' }

Write-Host 'Сборка Android APK...' -ForegroundColor Cyan
flutter build apk --release
if ($LASTEXITCODE -ne 0) { throw 'Сборка Android APK завершилась с ошибкой.' }

Write-Host 'Сборка Windows...' -ForegroundColor Cyan
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw 'Сборка Windows завершилась с ошибкой.' }

Write-Host ''
Write-Host 'СБОРКА УСПЕШНА' -ForegroundColor Green
Write-Host 'Android: build\app\outputs\flutter-apk\app-release.apk'
Write-Host 'Windows: build\windows\x64\runner\Release\ (скопируй всю папку)'
