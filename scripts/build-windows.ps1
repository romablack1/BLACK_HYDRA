$ErrorActionPreference = 'Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) { throw 'Flutter не найден в PATH.' }
if (-not (Test-Path 'windows/runner/CMakeLists.txt')) { throw 'Сначала один раз запусти .\scripts\prepare-platforms.ps1' }
dart format lib test
if ($LASTEXITCODE -ne 0) { throw 'dart format завершился с ошибкой.' }
flutter pub get
if ($LASTEXITCODE -ne 0) { throw 'flutter pub get завершился с ошибкой.' }
flutter analyze
if ($LASTEXITCODE -ne 0) { throw 'flutter analyze обнаружил ошибки.' }
flutter test
if ($LASTEXITCODE -ne 0) { throw 'flutter test завершился с ошибкой.' }
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw 'Сборка Windows завершилась с ошибкой.' }
Write-Host 'Windows bundle: build/windows/x64/runner/Release/ (копируй всю папку)' -ForegroundColor Green
