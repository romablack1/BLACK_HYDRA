$ErrorActionPreference = 'Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    throw 'Flutter не найден в PATH. Открой новый PowerShell после настройки Flutter PATH.'
}

$temp = Join-Path $env:TEMP ("black-hydra-bootstrap-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    Copy-Item pubspec.yaml (Join-Path $temp 'pubspec.yaml')
    Copy-Item lib/main.dart (Join-Path $temp 'main.dart')

    flutter create --no-pub --platforms=android,windows,linux --org com.blackhydra --project-name black_hydra .
    if ($LASTEXITCODE -ne 0) { throw 'flutter create завершился с ошибкой.' }

    Copy-Item (Join-Path $temp 'pubspec.yaml') pubspec.yaml -Force
    Copy-Item (Join-Path $temp 'main.dart') lib/main.dart -Force

    New-Item -ItemType Directory -Force android/app/src/main/kotlin/com/blackhydra/black_hydra, android/app/src/debug | Out-Null
    Copy-Item platform_templates/android/app/src/main/AndroidManifest.xml android/app/src/main/AndroidManifest.xml -Force
    Copy-Item platform_templates/android/app/src/debug/AndroidManifest.xml android/app/src/debug/AndroidManifest.xml -Force
    Copy-Item platform_templates/android/app/src/main/kotlin/com/blackhydra/black_hydra/MainActivity.kt android/app/src/main/kotlin/com/blackhydra/black_hydra/MainActivity.kt -Force
    Copy-Item platform_templates/android/app/src/main/kotlin/com/blackhydra/black_hydra/HydraAccessibilityService.kt android/app/src/main/kotlin/com/blackhydra/black_hydra/HydraAccessibilityService.kt -Force
    Copy-Item platform_templates/android/app/src/main/kotlin/com/blackhydra/black_hydra/ScreenCaptureService.kt android/app/src/main/kotlin/com/blackhydra/black_hydra/ScreenCaptureService.kt -Force
    New-Item -ItemType Directory -Force android/app/src/main/res/xml, android/app/src/main/res/values | Out-Null
    Copy-Item platform_templates/android/app/src/main/res/xml/hydra_accessibility_service.xml android/app/src/main/res/xml/hydra_accessibility_service.xml -Force
    Copy-Item platform_templates/android/app/src/main/res/values/hydra_strings.xml android/app/src/main/res/values/hydra_strings.xml -Force
    foreach ($density in @('mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi')) {
        $destination = "android/app/src/main/res/mipmap-$density"
        New-Item -ItemType Directory -Force $destination | Out-Null
        Copy-Item "platform_templates/android/app/src/main/res/mipmap-$density/ic_launcher.png" "$destination/ic_launcher.png" -Force
    }
    # Remove generated adaptive icons so Android falls back to our exact branded density PNGs.
    Remove-Item 'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml' -Force -ErrorAction SilentlyContinue
    Remove-Item 'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher_round.xml' -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force 'windows/runner/resources' | Out-Null
    Copy-Item 'platform_templates/windows_app_icon.ico' 'windows/runner/resources/app_icon.ico' -Force

    $gradleKts = 'android/app/build.gradle.kts'
    $gradleGroovy = 'android/app/build.gradle'
    if (Test-Path $gradleKts) {
        $content = Get-Content $gradleKts -Raw
        $content = $content -replace 'minSdk\s*=\s*[^\r\n]+', 'minSdk = 24'
        $content = $content -replace 'targetSdk\s*=\s*[^\r\n]+', 'targetSdk = 35'
        Set-Content -Path $gradleKts -Value $content -Encoding UTF8
    } elseif (Test-Path $gradleGroovy) {
        $content = Get-Content $gradleGroovy -Raw
        $content = $content -replace 'minSdkVersion\s+[^\r\n]+', 'minSdkVersion 24'
        $content = $content -replace 'targetSdkVersion\s+[^\r\n]+', 'targetSdkVersion 35'
        Set-Content -Path $gradleGroovy -Value $content -Encoding UTF8
    }

    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw 'flutter pub get завершился с ошибкой.' }

    if (Test-Path $gradleKts) {
        $finalGradle = Get-Content $gradleKts -Raw
        if ($finalGradle -notmatch 'minSdk\s*=\s*24' -or $finalGradle -notmatch 'targetSdk\s*=\s*35') {
            throw 'Не удалось подтвердить minSdk = 24 и targetSdk = 35 в android/app/build.gradle.kts.'
        }
    } elseif (Test-Path $gradleGroovy) {
        $finalGradle = Get-Content $gradleGroovy -Raw
        if ($finalGradle -notmatch 'minSdkVersion\s+24' -or $finalGradle -notmatch 'targetSdkVersion\s+35') {
            throw 'Не удалось подтвердить minSdkVersion 24 и targetSdkVersion 35 в android/app/build.gradle.'
        }
    }
    Write-Host 'Платформы подготовлены; minSdk=24 и targetSdk=35 проверены.' -ForegroundColor Green
} finally {
    Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue
}
