# Сборка BLACK HYDRA

## Windows (основной ПК/колледжный компьютер)

1. Распакуй ZIP, например в `C:\Users\<user>\Projects\BLACK_HYDRA_FLUTTER`.
2. Открой PowerShell в корне проекта.
3. Запусти:

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\scripts\prepare-platforms.ps1
```

4. Если подготовка прошла успешно, можно запустить полный цикл одной командой:

```powershell
.\scripts\build-all-windows.ps1
```

Либо выполнить вручную:

```powershell
dart format lib test
flutter pub get
flutter analyze
flutter test
flutter build windows --release
flutter build apk --release
```

Для Windows-сборки нужен установленный C++ toolchain из Visual Studio Build Tools. В самом Flutter-проекте нет Windows-плагинов WebView или `shared_preferences`, которые требовали бы нативной plugin-сборки. Windows использует `dart:io` для файлов и системный Edge/Chrome для Guacamole.

Windows release — это папка, а не одиночный переносимый EXE. Скопируй целиком `build\windows\x64\runner\Release\`.

## Android

Проверь `flutter doctor -v`, Android toolchain и лицензии. Подготовка проекта копирует Kotlin `MainActivity`, `HydraAccessibilityService` и `ScreenCaptureService`, Accessibility XML и ресурсы. Android `minSdk` устанавливается в 24, `targetSdk` — 35. MethodChannel обслуживает каталог приложения, URL/Moonlight, статус Accessibility, системные жесты и запрос MediaProjection; EventChannel передаёт JPEG-кадры в Dart.

```powershell
flutter build apk --release
```

APK будет в `build\app\outputs\flutter-apk\app-release.apk`.

Для установки через ADB:

```powershell
adb install -r build\app\outputs\flutter-apk\app-release.apk
```

## Linux / CachyOS

```bash
chmod +x scripts/*.sh
./scripts/prepare-platforms.sh
dart format lib test
flutter pub get
flutter analyze
flutter test
flutter build linux --release
```

Linux bundle: `build/linux/x64/release/bundle/`.

## Если `flutter create` сообщает о существующем проекте

Скрипт работает из корня проекта и сохраняет авторские `pubspec.yaml` и `lib/main.dart` во временную папку, затем восстанавливает их после генерации runner-папок. Не запускай `flutter create` из родительской папки.


## macOS (новое в 1.2.1)

Собирать только на настоящем Mac с Xcode и Flutter 3.50+:

```bash
xcode-select -p
flutter doctor -v
bash scripts/prepare-platforms-macos.sh
bash scripts/build-macos.sh
```

Результат: `build/macos/Build/Products/Release/Runner.app`. Скрипт подготовки генерирует Runner, копирует App Sandbox entitlements, Info.plist Automation usage description и AppIcon asset catalog из оригинального логотипа.

Первый запуск попросит системные права: Screen Recording для захвата экрана, Accessibility для мыши/клавиатуры и Automation для System Events. Выдай их вручную в System Settings → Privacy & Security. Если отказать, эти функции не будут работать; приложение не обходит системную защиту.

Подробности: `docs/MACOS_SUPPORT_RU.md`.

## Android APK (Linux/macOS/Linux shell)

В проект добавлен единый проверочный скрипт. Он получает зависимости, форматирует Dart, запускает анализ и тесты, затем собирает release APK:

```bash
flutter doctor -v
flutter doctor --android-licenses
chmod +x scripts/build-android.sh
./scripts/build-android.sh
```

Результат: `build/app/outputs/flutter-apk/app-release.apk`.

Скрипт использует текущую signing-конфигурацию проекта. Перед публикацией в Google Play замени debug signing на собственный release keystore и не храни пароли/ключи в репозитории.

## Linux / CachyOS KDE Wayland

Для сборки нужны Flutter/Dart из `pubspec.yaml` (Flutter 3.50+, Dart 3.14+), GTK3, CMake/Ninja, Clang и GIO Unix-FD API:

```bash
sudo pacman -S --needed clang cmake ninja pkgconf gtk3 glib2 ffmpeg
flutter doctor -v
chmod +x scripts/build-linux.sh scripts/install-linux-user.sh
./scripts/build-linux.sh
```

Скрипт выполняет `flutter pub get`, `dart format`, `flutter analyze`, `flutter test` и `flutter build linux --release`, затем создаёт `dist/black-hydra-linux-x64.tar.gz`. В Linux CMake-сборку включён отдельный `black_hydra_kwin_capture`: GIO helper передаёт KWin ScreenShot2 настоящий D-Bus Unix FD, а не номер дескриптора в виде текста.

Для установки из корня проекта:

```bash
./scripts/install-linux-user.sh build/linux/x64/release/bundle
```

Установщик копирует bundle в `~/.local/opt/black-hydra`, прописывает абсолютный `Exec` в `.desktop`-файлы приложения и скрытого capture helper, обновляет KDE Service Cache. Это необходимо для разрешения `X-KDE-DBUS-Restricted-Interfaces=org.kde.KWin.ScreenShot2`.

### Необязательные runtime-инструменты хоста

```bash
sudo pacman -S --needed spectacle grim ydotool wtype wl-clipboard
```

- KDE Plasma Wayland: сначала используется KWin `org.kde.KWin.ScreenShot2`; `spectacle -i -f -b -n -o` — fallback с 3-секундным пределом и паузой.
- Hyprland/wlroots: используется `grim`; при неудаче остаётся fallback на Spectacle.
- Мышь/клавиши: `ydotool` (для Wayland может потребоваться `ydotoold` и настроенный доступ к `/dev/uinput`), текст — `wtype` с fallback.
- Буфер обмена: `wl-copy` / `wl-paste`; в X11 остаётся `xclip` fallback.
- `ffmpeg` нужен для масштабирования и JPEG-сжатия кадров, а также конвертации raw-кадра KWin helper в JPEG.

На CachyOS KDE Wayland после обновления bundle рекомендуется установить его через `scripts/install-linux-user.sh`, а не запускать исполняемый файл вручную: KWin сверяет вызывающий executable с установленной desktop-entry записью.

## Проверка перед сборкой

Оба новых shell-скрипта можно проверить без запуска Flutter:

```bash
bash -n scripts/build-android.sh scripts/build-linux.sh scripts/install-linux-user.sh
```
