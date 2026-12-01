# BLACK HYDRA 1.2.1 — macOS client + host (этап 1 из 2)

Основа: исходники 1.2.0; Android, Linux и Windows ветки сохранены. Добавлена macOS-платформа и её native runner подготовка.

## Изменения

1. `host_server.dart`: macOS screen capture через `screencapture` + optional `sips` thumbnail; clipboard через `pbcopy`/`pbpaste`; mouse via `cliclick` с CoreGraphics/JXA fallback; keyboard/text через CoreGraphics JXA и System Events; макросы Show Desktop, sing-box Homebrew service restart, displaysleep, lock screen. KRDP явно обозначен как KDE-only.
2. `host_telemetry.dart`: CPU через `ps -A -o %cpu`; RAM через `vm_stat` + `sysctl hw.memsize`; температура CPU не публикуется, если нет поддерживаемого встроенного источника.
3. `SessionScreen`: встроенный WKWebView на macOS; Android WebView и wakelock behavior сохранены; Windows/Linux продолжают запускать системный браузер.
4. `ConnectionService`: системный браузер через `/usr/bin/open`; Moonlight через `open -a Moonlight`; scrcpy доступен как desktop host process.
5. macOS App Sandbox entitlements для Debug/Profile и Release: network client/server, Apple Events, Downloads; DebugProfile сохраняет Flutter JIT exemptions.
6. `prepare-platforms-macos.sh`: генерация runner, копирование entitlements/iconset, установка `NSAppleEventsUsageDescription`.
7. `build-macos.sh`: форматирование, pub get, analyzer, tests, затем `flutter build macos --release`.
8. AppIcon asset catalog с оригинальным фиолетовым логотипом пользователя.

## Ограничения

- Не скомпилировано в этой среде: Flutter/Dart/Xcode отсутствуют.
- Для финальной сборки нужен Mac с Xcode.
- Screen Recording, Accessibility и Automation требуют системного согласия.
- CPU temperature macOS не поддерживается в этом этапе.
